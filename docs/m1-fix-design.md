# M1 — Spec düzeltme tasarımı (Barış, 2026-11-19)

Kod yok, yalnızca tasarım. Mevcut migration'lara dokunulmaz. Tüm düzeltmeler tek yeni dosyaya gider:
`supabase/migrations/20260101000150_m1_spec_fixes.sql` (0150: `app_now()` ve yardımcılar 0200'den önce var olmalı).
INIT = `20260101000000_init_schema.sql`, RLS = `20260101000100_rls_and_privileges.sql`.

## 0. Ek bulgular
- **E1 fonksiyon yetkileri sızıyor.** RLS:49'daki `alter default privileges in schema public revoke execute ... from public, anon` PUBLIC için işe yaramaz; Supabase ayrıca yeni fonksiyonları `authenticated` ve `service_role`'a açar. İç fonksiyonlar (process_day_closures, enqueue_push, claim_push_batch…) uygulamadan çağrılabilir. Çözüm madde 10.
- **E2 Storage politikasında hata riski.** RLS:157/164'teki `((storage.foldername(name))[1])::uuid` dönüşümü bozuk yolda hata verir. Kontrol plpgsql yardımcı fonksiyonlara taşınır (madde 2-3).

## (1) Hesap silme: "silinince boş bırak"
- Şimdi: `couples.created_by`, `invites.created_by/accepted_by`, `couple_pauses.created_by`, `couple_days.covered_by` FK'lerinde ON DELETE yok → `deleteUser` FK ihlaliyle çöker (Apple 5.1.1(v) engeli).
- Çözüm: 5 sütunda `drop not null`; FK'ler `on delete set null` ile yeniden kurulur (`drop constraint if exists` + `add constraint`).
- Yeni iç fonksiyon `prepare_account_deletion(p_uid)` (yalnızca service_role, idempotent): aktif çift → `solo`; pending çift → `archived`; kullanılmamış davetler → `expires_at = app_now()`; gönderilmemiş push_outbox satırları silinir.
- `couple_days.done_user_ids` içinde silinen kimlik kalır; "tamamlandı" kontrolü `done_user_ids ∩ şu an çiftteki üyeler` ile yapılır.
- pgTAP: owner+partner+davet+mola+covered gün kur, owner'ı sil → `lives_ok`, couple durur, 5 sütun null, `confdeltype='n'`.

## (2) `proofs_select_members` katılım öncesi fotoğrafları gizlesin
- Şimdi: yalnızca `is_couple_member` bakıyor; sonradan katılan eski fotoğrafları açabilir (`can_view_since` ile çelişir).
- Çözüm: `can_view_proof(p_name text)` (stable, security definer, plpgsql): ad `^[0-9a-f-]{36}/[0-9a-f-]{36}/[0-9a-f-]{36}\.jpg$` değilse false (hata yok); klasör[2]=auth.uid() ise true; yoksa `goal_checkins` içinde `proof_path=p_name`, `couple_id=klasör[1]` ve `can_view_since(couple_id, created_at)` sağlayan satır varsa true.
- Politika yeniden: `bucket_id='proofs' and public.can_view_proof(name)`. Check-in'e bağlanmamış yüklemeler partnere görünmez.
- İndeks: `goal_checkins(proof_path) where proof_path is not null` (+ 02 §3'teki couple_id,created_at indeksi).
- pgTAP: B katılmadan önceki fotoğraf 0 satır, sonrası 1 satır; başka çift 0; bozuk yol hata vermez.

## (3) Fotoğraf upsert
- Şimdi: 01 §3.4 `upsert=true` ama UPDATE politikası yok → tekrar denemede 403. UPDATE açmak paylaşılmış fotoğrafı değiştirmeye izin verir.
- Çözüm: upsert kaldırılır, UPDATE politikası eklenmez. İstemci `upsert=false`; 409/Duplicate = başarı (yol `checkin_id` içerir, aynı ad hep aynı fotoğraf).
- `proofs_delete_own` daraltılır: yalnızca kendi klasörü ve hiçbir `goal_checkins.proof_path` ile eşleşmeyen dosya (`can_delete_proof`). Hesap silme service_role ile, etkilenmez.
- `proofs_insert_own` → `can_insert_proof(name)`: geçerli yol, klasör[2]=auth.uid(), kullanıcı o çiftte açık üye (`left_at is null`).
- Doküman: 01 §3.4 satır 90 → `upsert=false; 409 → başarı`.
- pgTAP: UPDATE reddedilir; bağlı dosya silinemez, bağsız silinir; başkasının klasörü/.png/arşiv çifti reddedilir.

## (4) `claim_push_batch`
- Şimdi: 05 §4.1 `for update skip locked` istiyor; PostgREST kilidi tutamaz.
- Çözüm (kiralama): `push_outbox.claimed_until timestamptz`; `claim_push_batch(p_limit int default 100, p_lease_seconds int default 120) returns jsonb` (yalnızca service_role). Seçim: `sent_at is null and attempts<5 and send_after<=app_now() and (claimed_until is null or claimed_until<app_now()) order by id limit p_limit for update skip locked`; seçilenlerde `attempts+1`, `claimed_until=app_now()+lease`; dönüş: satır + kullanıcının `device_tokens` listesi.
- Edge Function sonucu yazar: başarı → `sent_at`, `claimed_until=null`; hata → `last_error`, `claimed_until=null`; 410/BadDeviceToken → jeton silinir. attempts=5 ölü kayıt, `purge_old_data` 30 gün sonra siler.
- Risk: kira (120 sn) cron aralığından (60 sn) uzun olmalı.
- pgTAP: authenticated → permission denied; ikinci çağrı aynı satırı vermez; +3 dk sonra tekrar döner (attempts=2); gelecek send_after ve attempts=5 dönmez.

## (5) push_outbox.couple_id
- `couple_id uuid references couples(id) on delete cascade` (null olabilir) + indeks `(couple_id) where sent_at is null`. `enqueue_push` imzasına `p_couple_id` eklenir. `archive_couple`: `delete from push_outbox where couple_id=X and sent_at is null`.
- pgTAP: X için 2 bekleyen + 1 gönderilmiş, Y için 1 → arşivden sonra X'in bekleyenleri silinir, diğerleri kalır.

## (6) Apple jeton iptali zorunlu (H5)
- Apple, Sign in with Apple'lı uygulamada hesap silerken iptali zorunlu tutar; yoksa uygulama reddedilir.
- Çözüm: silme anında yeniden doğrulama (yenileme jetonu saklanmaz). İstemci `authorization_code` alır; `delete-account` gövdesi `{ apple_authorization_code?: string }`. Apple kimliği var ve kod yoksa `400 ERR_APPLE_REAUTH_REQUIRED`. Sunucu kodu `appleid.apple.com/auth/token` ile jetona çevirir, `auth/revoke` ile iptal eder (client_secret = ES256 JWT: APPLE_TEAM_ID, APPLE_KEY_ID, APPLE_PRIVATE_KEY, client_id = bundle id). İptal başarısızsa kullanıcı silinmez (invalid_grant → ERR_APPLE_REAUTH_REQUIRED, geçici hata → 503).
- Sıra: `prepare_account_deletion` → Apple iptali → fotoğrafları sil → `deleteUser`. Production'da Apple env eksikse fail-fast; yerelde mock.
- Etki: 10 H5 "M9'dan önce zorunlu"; 04 silme ekranına "Apple ile onayla"; 11'e hata metni. DB değişikliği yok.
- Deno testi (sahte fetch): kodsuz 400; kodla token+revoke `deleteUser`'dan önce; revoke 500 → deleteUser çağrılmaz; OTP kullanıcısında Apple çağrısı yok.

## (9) İsim birliği
- Tek fonksiyon: `apply_stage_logic(p_couple_id uuid)` (eşikler, Plus sınırı, olaylar, push). Aşama düşmez (GR-015). Çağıran: `submit_checkin`, webhook. 03 GR-020 düzeltilir. Migration'da iş yok; 0200'de bu adla yazılır.
- pgTAP: `has_function('apply_stage_logic')`, `hasnt_function('apply_plus_stage_cap')`, T-GR-012, Plus bitince aşama 4 kalır.

## (10) search_path + yetkiler
- `is_couple_member`, `can_view_since`, `shares_couple_with`, `handle_new_user` → `alter function ... set search_path = public, pg_temp`.
- E1: `alter default privileges revoke execute on functions from public;` ve `in schema public ... from anon, authenticated;`; mevcut 4 fonksiyonda `revoke all ... from public, anon`; 3 yardımcıya `grant execute to authenticated`; `handle_new_user` kimseye.
- Kural (02 §3b, 05): her RPC `revoke all from public, anon, authenticated` + `grant execute to authenticated`; her iç fonksiyon aynı revoke + gerekirse `grant to service_role`.
- pgTAP: security definer fonksiyonların hepsinde proconfig `search_path=public, pg_temp`; anon hiçbir public fonksiyonu çalıştıramaz; iç fonksiyon listesinde authenticated false.

## (11) `app_now()`
- `public.app_now() returns timestamptz language sql stable set search_path=public, pg_temp` = `coalesce(nullif(current_setting('app.now_override', true), '')::timestamptz, now())`; invoker; authenticated + service_role execute. PostgREST istemcileri özel GUC ayarlayamaz (Sinan doğrular).
- Zamana bağlı varsayılanlar `app_now()` olur: tüm `created_at`, `invites.expires_at`, `push_outbox.send_after`, `device_tokens.last_seen_at`, `cover_tokens_reset_on` (= `date_trunc('month', app_now() at time zone 'UTC')::date`, GR-033 UTC ayı).
- pgTAP: ayar yokken now(); override sonrası o değer; boş string → now(); eklenen satırın created_at'i override'a eşit.

## (12) cover_tokens ve davet süresi ayardan
- `couple_members_cover_tokens_check` kalkar, yerine `cover_tokens >= 0`; varsayılan 2 kalkar (NOT NULL kalır). `create_couple`/`accept_invite` ayardan yazar; `refresh_cover_tokens` ay başında ayardaki sayıya eşitler.
- Yeni `public.game_rules() returns jsonb` (stable, definer); tüm fonksiyonlar ayarı buradan okur.
- `invites.expires_at` varsayılanındaki `7 days` kalkar; `create_couple`/`regenerate_invite` `invite.ttl_days` ayarından yazar.
- pgTAP: ayar 3 → üye jetonu 3; -1 reddedilir; jetonsuz ekleme hata; davet `expires_at = app_now()+ttl_days`.

## (13) Gün kapanışı ve saat dilimi
Sorunlar: GR-004 "gece yarısı + 3 saat" ile GR-003 "yerel 03:00'ten önce" saat geçişi gecelerinde 1 saat ayrışıyor; 05 §3 "en geç saat dilimi / owner tz" belirsiz (owner silinmiş olabilir); mola tarihlerinde 1 gün kayma.
- **K1** `closes_at = max_m(((D+1)::timestamp + grace_hours*interval '1 hour') AT TIME ZONE m.tz)`; GR-003 penceresi aynı tanım. `rescue_ends_at = closes_at + rescue_hours` (gerçek saat). T-GR-001 değişmez.
- **K2** Tek hesap noktası: `local_day(p_uid)` ve `day_window(p_couple_id, p_day)` → `(closes_at, rescue_ends_at)`. Üye kümesi = satır oluşurken çiftteki üyeler; tz değişince yeniden hesaplanmaz (GR-005).
- **K3** `last_closable_day = min_m((app_now() at time zone m.tz)::date) - 1`; işlemci eksik günleri buraya kadar oluşturur. "owner tz" hiçbir yerde kullanılmaz.
- **K4** `accept_invite` çiftin `open` günlerinin `closes_at/rescue_ends_at` değerini yeni üye kümesiyle yeniden hesaplar (yalnızca ileri, `greatest`).
- **K5** Mola: `starts_on` = çağıranın yerel bugünü, `ends_on = starts_on + days - 1` (son gün dahil), `paused_until = ends_on`; `starts_on ≤ D ≤ ends_on` → `paused`. Bugünün satırı `open` ise `paused`, `complete` ise aynen kalır. `last_closable_day ≥ ends_on` olunca otomatik biter (olay `resumed`).
- **K6** Jeton yenileme UTC ayına göre.
- Migration'a yalnızca `local_day` ve `day_window` girer; kalanı 0200/0300 ve 03/05 dokümanlarına.
- pgTAP: T-GR-001 aynen; NY D=2026-10-31 → `closes_at=2026-11-01 08:00Z`; NY D=2027-03-13 → `2027-03-14 07:00Z`; geri alma gecesi yerel 02:30'da `for_yesterday` kabul; İstanbul+NY, 21 Kas 02:00Z → `last_closable_day=19 Kas`; `pause_couple(1)` yalnızca bugünü `paused` yapar.

## (7), (8), (14)–(17)
ceo raporu repoda bulunamadı; bu maddeler atlandı.

## Doküman güncelleme listesi
01 §3.4 · 02 §3b · 03 GR-003/004/020/033/055 + §1'e K1–K5 · 05 satır 7, §1.15, §1.20, §3, §4.1, §4.3 · 10 H5 · DECISIONS.md'ye birer satır.

## Uygulama sırası (0150, her adım ayrı commit)
1. `app_now`, `game_rules`, `local_day`, `day_window` (+ testler 11, 13)
2. Yetki ve search_path (E1) (+ test 10)
3. FK ve NOT NULL (madde 1) (+ silme testi)
4. Varsayılanlar, cover_tokens, davet süresi (11, 12)
5. push_outbox: couple_id, claimed_until, claim_push_batch (4, 5)
6. Storage yardımcıları, politikalar, indeksler (2, 3)
7. `supabase db reset && supabase test db` yeşil → Sinan denetler → Umut doğrular.

## Riskler
- Fotoğraf görünürlüğü check-in'e bağlı: check-in gelene kadar partner görmez (istenen).
- Kira süresi cron aralığından uzun olmalı, yoksa çift push.
- K1 yalnızca saat geçişi gecelerinde eski formülden farklıdır.

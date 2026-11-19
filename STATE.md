# STATE — Hatchling
Updated: 2026-11-20 · Branch: m2-core-functions · Last commit: 2c-2 migration (bkz. git log)

## Objective
Çiftler/yakın arkadaşlar için iPhone uygulaması (birlikte yaratık büyütme). Spec: docs/00–11, CLAUDE.md, supabase/migrations. Plan: ceo 16 aşama (~30–40 oturum). Sıradaki: Aşama 2c (oyun çekirdeği, 0200 devamı).

## Done (with evidence)
- Aşama 0 (M0 iskelet): xcodegen, supabase db reset, check-secrets temiz.
- Aşama 1 (spec düzeltmeleri) bitti: tasarım docs/m1-fix-design.md, migration 20260101000150_m1_spec_fixes.sql, 6 pgTAP dosyası. Umut doğruladı: db reset OK, supabase test db 65 test PASS, check-secrets clean, xcodegen OK, eski migration'lar değişmedi. Sinan denetledi: kritik/yüksek/orta bulgu yok (SHIP).
- Mola kararı (Soydan onaylı): N gün mola bugün dahil (ends_on = starts_on + N - 1).
- Main'e birleştirildi (m0+m1) ve GitHub'a gönderildi: github.com/soydankucuk/hatchling (private). Soydan: bu repoya push için tekrar sorma.
- Aşama 2a+2b bitti (dal m2-core-functions, GitHub'da): supabase/tests/00_helpers.test.sql + migration 20260101000200_functions_core.sql (create_couple, regenerate_invite, peek_invite, accept_invite, create_goal, update_goal, archive_goal, reorder_goals, rename_creature, update_timezone, user_has_plus, couple_has_plus). Doğrulama: db reset OK, supabase test db 11 dosya / 171 test PASS, check-secrets clean. Umut/altan henüz bakmadı (2c sonunda toplu).

- Aşama 2c-1 bitti (dal m2-core-functions): migration 20260101000250_functions_game_core.sql (enqueue_push, recompute_streak, apply_stage_logic, submit_checkin, accept_invite'a partner_joined push). Sinan şartları (proof_path tam yol + storage kontrolü, verification eşitliği) uygulandı. Testler: 00_helpers'a make_couple/make_goal, 11–15 numaralı yeni 5 dosya. Doğrulama: db reset OK, supabase test db 16 dosya / 316 test PASS, check-secrets clean. Umut/altan henüz bakmadı.

- Aşama 2c-2 bitti (dal m2-core-functions): migration 20260101000300_functions_game_rest.sql (send_nudge, mark_nudges_read, use_cover_token, pause_couple, resume_couple, archive_couple, get_home_state, get_memory, get_memory_for_couple, list_past_couples). Testler: 16–20 numaralı 5 dosya + sim_30_days.sql (T-GR-004/016 dahil). Doğrulama: db reset OK, supabase test db 22 dosya / 504 test PASS, check-secrets clean. Umut/altan henüz bakmadı.

- altan inceleme düzeltmeleri bitti (dal m2-core-functions): migration 20260101000310_review_fixes.sql (submit_checkin kapanmış günde ERR_LATE_WINDOW_CLOSED, accept_invite kilit sırası çift->davet, reorder_goals kişisel hedef filtresi), test 21_review_fixes (8 test), 09_goals testi güncellendi. Doğrulama: db reset OK, supabase test db 23 dosya / 512 test PASS, check-secrets clean. Umut henüz bakmadı.

## In progress
- Yok. Dal m2-core-functions, main'e birleştirilmedi.

## Next action (resume here)
1. Aşama 2c-3 (yeni migration 20260101000350): process_day_closures, enqueue_morning_reminders, refresh_cover_tokens, cron işleri; T-GR-003/005/008 testleri; sim_30_days.sql içindeki "processor stand-in" satırlarını gerçek işlemciyle değiştir.
2. Edge Function'da MUTLAKA (DECISIONS "Sinan"): delete-account p_uid JWT'den, fotoğraflar silinir; gönderim kira süresi aşılınca sent_at işaretlemesin.
3. Umut (verifier) + altan (code-reviewer) 2a–2c'yi birlikte doğrulasın; sonra m2'yi main'e birleştir, push et.
4. Sözleşme notları: accept_invite/peek_invite geçersiz kodda {"error":"ERR_INVITE_INVALID"} döner. submit_checkin cevabında bonus_xp ve replayed var. get_home_state couple'sız kullanıcıda hata vermez (blokları null). Memory cursor created_at'tır, sayfa aynı zamanlı satırları bölmez (DECISIONS M2c-2).

## Blockers / approvals needed
- Opus yalnızca Barış (Aşama 1, bitti) ve Sinan (5b) için onaylı; yenisi için sor.
- Dış servisler (SMTP, PostHog, Sentry, RevenueCat) ve yayın: önce Soydan'a sor. Bu repoya GitHub push serbest (private).
- Apple Developer üyeliği (99$) iPhone temeli (~Aşama 8) sonrasında.
- Grafik: Soydan serbest bıraktı (GitHub/ücretsiz asset ya da kendim çizerim). Öneri: yaratığı SwiftUI/SVG ile kendim çizerim; dışarıdan alınırsa önce lisansı özetle.

## Decisions (why)
- Tasarım: paketteki mercan/şeftali palet — sevimli yaratık ürününe uyuyor; DESIGN.md yapılacak.
- Sunucu bölgesi Frankfurt — GDPR kolaylığı.
- Onboarding'de paywall yok — 07 belgesindeki kural.
- Kod yazımı Sonnet; aynı anda tek agent kod yazar; yazan kendini onaylamaz.
- Detaylar: docs/DECISIONS.md.

## Known facts / gotchas
- Güvenlik hook'u (guard-bash) korumalı yollarda `rm -rf`'i engeller; dolanma, Soydan'a söyle.
- Hook `.env` geçen komutları engeller; .env.example elle kopyalanır.
- `supabase start` ekrana yerel demo anahtarları yazar (herkeste aynı, sır değil).
- Docker için Mac'te boş disk gerekir; 26 GB boş.
- Bash'te sudo yok: şifre isteyen kurulumlar Terminal.app'te yapılır.
- Spec'in ilk geçici kopyası scratchpad'de; kalıcı olan projeler/hatchling.
- Seed dosyası yok (supabase/seed.sql), uyarı zararsız.
- Eksik insan işleri: SMTP, demo hesap, şikâyet rutini, Supabase Pro, Paid Apps sözleşmesi.

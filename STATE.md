# STATE — Hatchling
Updated: 2026-11-19 · Branch: m0-bootstrap · Last commit: 0103a70 (+ bu STATE.md)

## Objective
Çiftler/yakın arkadaşlar için iPhone uygulaması (birlikte yaratık büyütme). Spec: docs/00–11, CLAUDE.md, supabase/migrations. Plan: ceo (Opus) 16 aşamalık plan çıkardı (~30–40 oturum). Sıradaki hedef Aşama 1: spec düzeltmeleri.

## Done (with evidence)
- Spec ~/AgentOfisi/projeler/hatchling'e kopyalandı, git kuruldu.
- Araçlar kuruldu: xcodegen 2.48, supabase CLI 3.2, deno 2.9.8, Docker Desktop 29.9.3 (Xcode 26.2 mevcut).
- Aşama 0 (M0 iskelet) tamam: `xcodegen generate` hatasız; `supabase db reset` iki migration'ı hatasız uyguladı; check-secrets temiz.
- Disk temizlendi: 26 GB boş.

## In progress
- Yok. Aşama 0 bitti. Dal m0-bootstrap henüz main'e birleştirilmedi.

## Next action (resume here)
1. STATE.md'yi oku; yeni dal aç (örn. `m1-spec-fixes`).
2. Aşama 1: Barış (backend-architect, Opus onaylı) şu sorunların düzeltme tasarımını yapar (kod yazmaz): (1) hesap silme: couples.created_by, invites.created_by/accepted_by, couple_pauses.created_by, couple_days.covered_by için "silinince boş bırak"; (2) storage `proofs_select_members` katılım öncesi fotoğrafları da gizlesin; (3) fotoğraf upsert için storage update kuralı ya da upsert kaldır; (4) push_outbox için `claim_push_batch` iç fonksiyonu; (5) push_outbox'a couple_id sütunu (archive_couple için); (6) Apple jeton iptali zorunlu (H5); (9) apply_plus_stage_cap/apply_stage_logic isim birliği; (10) search_path = public, pg_temp; (11) app_now() tanımı; (12) cover_tokens sınırı ayardan; (13) gün kapanışı saat dilimi belirsizliği. Orta/küçük çelişkiler (7, 8, 14–17) ceo raporunda.
3. Sonra kışlık düzeltme migration'ını yazar (yeni dosya, mevcutlara dokunmadan), Sinan storage ve RLS'i denetler (Opus onaylı), Umut doğrular. Testler pgTAP: `supabase test db`.

## Blockers / approvals needed
- Opus yalnızca Barış (Aşama 1) ve Sinan (5b) için onaylı.
- Dış servisler (SMTP, PostHog, Sentry, RevenueCat), yayın, GitHub'a gönderme: önce Soydan'a sor.
- Apple Developer üyeliği (99$) iPhone temeli (~Aşama 8) sonrasında.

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

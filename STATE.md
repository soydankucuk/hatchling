# STATE — Hatchling
Updated: 2026-11-19 · Branch: m1-spec-fixes · Last commit: 5a748d9 (+ bu STATE.md)

## Objective
Çiftler/yakın arkadaşlar için iPhone uygulaması (birlikte yaratık büyütme). Spec: docs/00–11, CLAUDE.md, supabase/migrations. Plan: ceo 16 aşama (~30–40 oturum). Sıradaki: Aşama 2 (0200 oyun fonksiyonları, planı ceo/09-build-plan'dan al).

## Done (with evidence)
- Aşama 0 (M0 iskelet): xcodegen, supabase db reset, check-secrets temiz.
- Aşama 1 (spec düzeltmeleri) bitti: tasarım docs/m1-fix-design.md, migration 20260101000150_m1_spec_fixes.sql, 6 pgTAP dosyası. Umut doğruladı: db reset OK, supabase test db 65 test PASS, check-secrets clean, xcodegen OK, eski migration'lar değişmedi. Sinan denetledi: kritik/yüksek/orta bulgu yok (SHIP).
- Mola kararı (Soydan onaylı): N gün mola bugün dahil (ends_on = starts_on + N - 1).

## In progress
- Yok. Dal m1-spec-fixes, main'e birleştirilmedi (m0-bootstrap de birleştirilmedi — dallar zincir).

## Next action (resume here)
1. Soydan'dan dalları main'e birleştirme onayı al (m0-bootstrap + m1-spec-fixes), sonra yeni dal (örn. m2-core-functions).
2. Aşama 2: 0200 migration (create_couple, accept_invite, archive_couple, enqueue_push, apply_stage_logic, submit_checkin, gün işlemcisi). Önce docs/09-build-plan.md ve 03/05'i oku, kısa plan çıkar, onay al.
3. 0200'de MUTLAKA yapılacaklar (DECISIONS.md "Sinan" satırı): submit_checkin proof_path = couple/caller/checkin_id.jpg şartı + test; delete-account p_uid JWT'den; fotoğraf dosyaları silinir; gönderim kira süresi aşılınca sent_at işaretlemesin.
4. 0200'e kalan testler: create_couple/accept_invite jeton sayısı, archive_couple push silme, has_function(apply_stage_logic), K3–K5 (mola, davet sonrası gün yeniden hesabı).
5. ceo raporundaki madde 7, 8, 14–17 repoda yok: docs'tan yeniden çıkar ya da Soydan'a sor.

## Blockers / approvals needed
- Opus yalnızca Barış (Aşama 1, bitti) ve Sinan (5b) için onaylı; yenisi için sor.
- Dış servisler (SMTP, PostHog, Sentry, RevenueCat), yayın, GitHub'a gönderme: önce Soydan'a sor.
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

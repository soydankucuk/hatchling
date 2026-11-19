# STATE — Hatchling
Updated: 2026-11-19 · Branch: m2-core-functions · Last commit: 804abc6 (+ bu STATE.md)

## Objective
Çiftler/yakın arkadaşlar için iPhone uygulaması (birlikte yaratık büyütme). Spec: docs/00–11, CLAUDE.md, supabase/migrations. Plan: ceo 16 aşama (~30–40 oturum). Sıradaki: Aşama 2c (oyun çekirdeği, 0200 devamı).

## Done (with evidence)
- Aşama 0 (M0 iskelet): xcodegen, supabase db reset, check-secrets temiz.
- Aşama 1 (spec düzeltmeleri) bitti: tasarım docs/m1-fix-design.md, migration 20260101000150_m1_spec_fixes.sql, 6 pgTAP dosyası. Umut doğruladı: db reset OK, supabase test db 65 test PASS, check-secrets clean, xcodegen OK, eski migration'lar değişmedi. Sinan denetledi: kritik/yüksek/orta bulgu yok (SHIP).
- Mola kararı (Soydan onaylı): N gün mola bugün dahil (ends_on = starts_on + N - 1).
- Main'e birleştirildi (m0+m1) ve GitHub'a gönderildi: github.com/soydankucuk/hatchling (private). Soydan: bu repoya push için tekrar sorma.
- Aşama 2a+2b bitti (dal m2-core-functions, GitHub'da): supabase/tests/00_helpers.test.sql + migration 20260101000200_functions_core.sql (create_couple, regenerate_invite, peek_invite, accept_invite, create_goal, update_goal, archive_goal, reorder_goals, rename_creature, update_timezone, user_has_plus, couple_has_plus). Doğrulama: db reset OK, supabase test db 11 dosya / 171 test PASS, check-secrets clean. Umut/altan henüz bakmadı (2c sonunda toplu).

## In progress
- Yok. Dal m2-core-functions, main'e birleştirilmedi.

## Next action (resume here)
1. Aşama 2c: oyun çekirdeği (0200 devamı ya da 0250): submit_checkin, recompute_streak, apply_stage_logic, enqueue_push, send_nudge, mark_nudges_read, use_cover_token, pause_couple, resume_couple, archive_couple, get_home_state, get_memory, get_memory_for_couple, list_past_couples. Önce docs/03, 05 §1.9–2 oku, kısa plan sun.
2. MUTLAKA (DECISIONS "Sinan"): submit_checkin proof_path = couple/caller/checkin_id.jpg şartı + test; (Edge Function'da) delete-account p_uid JWT'den, fotoğraf dosyaları silinir; gönderim kira süresi aşılınca sent_at işaretlemesin.
3. Testler: T-GR-001…020 (03 §10), has_function(apply_stage_logic), archive_couple push silme, K3–K5, partner_joined push (enqueue_push gelince accept_invite'a ekle), sim_30_days.sql.
4. Sonra: Umut (verifier) + altan (code-reviewer) 2a–2c'yi birlikte doğrulasın; sonra m2'yi main'e birleştir, push et.
5. Sözleşme notu: accept_invite/peek_invite geçersiz kodda hata fırlatmaz, {"error":"ERR_INVITE_INVALID"} döner (iOS M4/M5'te `error` anahtarına bak).
6. ceo raporu madde 7, 8, 14–17 repoda yok: 2c yazılırken docs boşlukları DECISIONS'a işlenir.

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

***

flutter run
flutter run --release

flutter clean
flutter pub get

dart run build_runner build   # only Drift; never with --delete-conflicting-outputs


# 🟣 LUCID – Project Specification

**Version:** 2.0
**Target Platform:** Android / iOS (Flutter)
**Architecture:** Offline-First, Local AI
**Design Philosophy:** "Eternal Minimalism" – Magic, Dreamy, Fluid.

---

## 1. Executive Summary
**Lucid** to prywatny, w pełni działający offline dziennik snów i przemyśleń. Aplikacja wykorzystuje lokalne modele AI (Whisper) do zamiany mowy na tekst. Interfejs jest głęboko immersyjny, oparty na czerni i fioletowych gradientach, służący do analizy intensywności snów poprzez wizualizację danych (Waveforms & Heatmaps).

## 2. Tech Stack ("The Golden Stack")
Zestaw technologii dobrany pod kątem maksymalnej wydajności i szybkości developmentu.

*   **Framework:** Flutter (stable), Android only for now.
*   **State Management:** Riverpod 2 (`flutter_riverpod`, written by hand, no codegen).
*   **Database:** **Drift** on SQLite (`drift`, `drift_flutter`) with an FTS5 search index.
*   **Audio:** `record` (AAC m4a), `just_audio` (one shared player), waveform peaks stored per entry. Files are saved to `Music/Lucid` through MediaStore.
*   **Speech-to-Text (offline):** **`sherpa_onnx`** with models downloaded on demand (fast tier now, quality tier slot kept empty), decoding via the local Kotlin plugin `packages/lucid_native`.
*   **Background:** `workmanager` (auto-backup), strictly constrained jobs.
*   **UI Utils:** `intl`, `google_fonts` (Outfit bundled in `assets/google_fonts`), `share_plus`.

---

## 3. Design System

*   **Paleta Kolorów:**
    *   **Background:** `#000000` (Absolute Black).
    *   **Surface:** `#121212` (Dark Grey - dla kart).
    *   **Primary Gradient:** `LinearGradient(colors: [0xFF4A00E0, 0xFF8E2DE2])` (Fiolet do Różu).
    *   **Text Primary:** `#FFFFFF` (White).
    *   **Text Secondary:** `#757575` (Dim Grey).
    *   **Divider Line:** `Colors.white.withOpacity(0.1)`.
*   **Typografia:** Czysta, nowoczesna, lekko rozstrzelona.

---

## 4. Architektura Danych (Drift)

Tabele są w `lib/data/db/tables.dart` (baza `lucid_v2.sqlite`): wpisy (tytuł, tekst, nazwa pliku audio **względna**, czas trwania, piki fali, data, kategoria, stan transkrypcji), kategorie, komendy tekstowe oraz indeks FTS do wyszukiwania. Repozytoria: `lib/data/v2/`.

---

## 5. Funkcjonalności i UI (Szczegółowe Wymagania)

### A. Ekran Główny: Dashboard (Lista Wpisów)

To główny widok aplikacji. Musi być czytelny i chronologiczny.

1.  **Struktura Listy (Grouped List):**
    *   Lista jest podzielona na sekcje dni.
    *   **Separator Dnia:** Pomiędzy wpisami z różnych dni znajduje się subtelna, półprzezroczysta linia (`Divider`) oraz nagłówek z datą (np. "Wtorek, 12 Grudnia").
    *   Jeśli w danym dniu jest kilka wpisów, linia oddziela tylko dzień od dnia, a nie wpisy wewnątrz dnia.

2.  **Karta Wpisu (Entry Card):**
    *   Tło karty: `#121212` lub przezroczyste z delikatnym obramowaniem (zależy od "czucia" minimalizmu).
    *   **Pasek Kategorii:** Po lewej stronie karty znajduje się pionowy pasek (width: 4px) w kolorze kategorii.

    **Wariant 1: Wpis z Audio (Priorytet Waveform)**
    *   **Układ:**
        *   **Góra (Header):**
            *   Lewa: **Tytuł** (Bold, White).
            *   Prawa: **Godzina** (np. "08:42", mała, szara).
        *   **Środek (Main Content):** To jest największa sekcja.
            *   Lewa/Środek: **Waveform** (Statyczny podgląd z pliku). Rozciągnięty na szerokość. Kolor fali = Kolor Kategorii.
            *   Prawa: **Przycisk Play/Pause** (Icon Button).
        *   **Dół (Footer):**
            *   **Zajawka tekstu:** Pierwsze zdanie transkrypcji (Max 1 linia, overflow ellipsis, kolor szary).

    **Wariant 2: Wpis tylko Tekstowy**
    *   **Układ:**
        *   **Góra:** Tytuł (Lewa), Godzina (Prawa).
        *   **Środek:** Treść notatki. Wyświetlamy więcej tekstu (np. max 4-5 linii), aby wypełnić brak Waveformu.

### B. Ekran Nagrywania (Recorder)
1.  **Stan Jałowy:** Duży przycisk mikrofonu na dole, puste pole na środku.
2.  **Stan Nagrywania:**
    *   Na środku ekranu animowana, żywa wizualizacja fali (`RecorderWaveforms`).
    *   Timer liczący czas.
    *   Przycisk "Stop/Zatwierdź".
3.  **Proces Post-Recording:**
    *   Po zatrzymaniu: Loader "Przetwarzanie snu..." (W tle działa `Sherpa ONNX`).
    *   Przejście do ekranu edycji, gdzie tekst jest już wstępnie wpisany przez AI.

### C. Kalendarz "Heatmap"
1.  Siatka miesiąca.
2.  Dni zawierają kolorowe znaczniki (klocki/kropki) odpowiadające kategoriom nagrań z tego dnia.
3.  **Intensywność:** Przezroczystość koloru zależy od długości nagrania w stosunku do najdłuższego nagrania w miesiącu.
4.  **Astro-layer:** Ikony pełni/nowiu księżyca w rogu komórek dni.

### D. Settings & Navigation
*   **Bottom Bar:** Customowy, unoszący się nad dnem. 5 elemtów (białe ikony na czarnym tle): Lista, Kalendarz, Dodaj (Filoteowy +) , Wyszukaj, Ustawienia.

---

## 6. Struktura kodu

- `lib/core/` log, motyw, klawiatura, zadania w tle, magazyn audio
- `lib/data/db/`, `lib/data/v2/` baza Drift i repozytoria, import starych kopii
- `lib/features/` journal, recorder, calendar, search, stats, settings, shell, transcription, migration
- `packages/lucid_native/` wtyczka Kotlin (dekoder m4a, bateria, powiadomienie)

Szczegóły: `CLAUDE.md`, `docs/REWORK_PLAN.md`, `docs/PERF.md`, `docs/SOAK_TEST.md`.

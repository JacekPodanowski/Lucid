enum MoonEvent { none, newMoon, firstQuarter, fullMoon, lastQuarter }

class MoonPhase {
  // Znany nów: 11 stycznia 2024, 11:57 UTC
  static final DateTime _referenceNewMoon = DateTime.utc(2024, 1, 11, 11, 57);
  static const double _synodicMonth = 29.53058867;

  /// Zwraca wydarzenie księżycowe dla danej daty kalendarzowej,
  /// stosując zasadę: dzień księżycowy trwa od 12:00 danego dnia do 12:00 dnia następnego.
  /// Czyli jeśli pełnia jest 15-go o 04:00 (przed 12:00), to przypisujemy ją do 14-go.
  static MoonEvent getEvent(DateTime date) {
    // Sprawdzamy zakres od [Data 12:00] do [Data+1 12:00]
    // Ustawiamy środek tego zakresu jako punkt odniesienia (Data 24:00 / Data+1 00:00)
    // Ale bardziej precyzyjnie: obliczmy wiek księżyca w tym oknie.
    
    // Punkt startowy dnia księżycowego: Data godzina 12:00
    final DateTime startWindow = DateTime(date.year, date.month, date.day, 12, 0);
    // Punkt końcowy: Data+1 godzina 12:00
    final DateTime endWindow = startWindow.add(const Duration(hours: 24));

    // Sprawdzamy czy w tym oknie występuje dokładna faza
    // Obliczamy przybliżony numer cyklu od referencyjnego nowiu
    final double daysSinceRef = startWindow.difference(_referenceNewMoon).inMinutes / 1440.0;
    final int currentCycle = (daysSinceRef / _synodicMonth).round();

    // Obliczamy dokładne czasy faz dla tego cyklu
    // 0.0 = Nów, 0.25 = I Kwadra, 0.5 = Pełnia, 0.75 = III Kwadra, 1.0 = Nów (kolejny)
    
    final Map<MoonEvent, double> phases = {
      MoonEvent.newMoon: 0.0,
      MoonEvent.firstQuarter: 0.25,
      MoonEvent.fullMoon: 0.5,
      MoonEvent.lastQuarter: 0.75,
    };

    for (final entry in phases.entries) {
      final double phaseFraction = entry.value;
      
      // Obliczamy czas wystąpienia tej fazy w bieżącym cyklu
      // Time = Reference + (Cycle + Fraction) * SynodicMonth
      // Musimy sprawdzić cykl obecny oraz sąsiednie, bo zaokrąglenie cycle mogło przeskoczyć
      
      for (int cycleOffset = -1; cycleOffset <= 1; cycleOffset++) {
        final double totalCycles = currentCycle + cycleOffset + phaseFraction;
        final double daysToAdd = totalCycles * _synodicMonth;
        final DateTime phaseTime = _referenceNewMoon.add(Duration(milliseconds: (daysToAdd * 86400000).round()));
        
        // Konwersja do czasu lokalnego (bo startWindow jest lokalne)
        final DateTime localPhaseTime = phaseTime.toLocal();

        if (localPhaseTime.isAfter(startWindow) && localPhaseTime.isBefore(endWindow)) {
          return entry.key;
        }
        
        // Krawędź (równo 12:00 zaliczamy do dnia bieżącego)
        if (localPhaseTime.isAtSameMomentAs(startWindow)) {
          return entry.key;
        }
      }
    }

    return MoonEvent.none;
  }
}

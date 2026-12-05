# Algoritmegids

Een onafhankelijke, begrijpelijke ingang tot het Algoritmeregister van de Nederlandse overheid, aangevuld met uitleg over de AI Act en uitspraken van de rechter.

Website: https://algoritmegids.nl

## Wat zit hierin
- `index.html`: de hele site (HTML, CSS en JavaScript, zonder externe afhankelijkheden).
- `data/`: open data uit het Algoritmeregister en de Rechtspraak, klaargezet door het script.
- `fonts/`: zelf gehoste lettertypen (Archivo en IBM Plex, SIL Open Font License).
- `scripts/build-data.ps1`: haalt de data opnieuw op uit de open bronnen.

## Data verversen
```powershell
powershell -ExecutionPolicy Bypass -File scripts/build-data.ps1
```

Onafhankelijk portfolioproject van Houssain El Messaoudi. Geen dienst van de overheid en geen juridisch advies.
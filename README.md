# NeuralMt4Chart / NN-Remind

**Tomáš Bělák · [REMIND.CZ](https://remind.cz)**

Desktopová laboratoř neuronových sítí a genetických populací nad tržními časovými řadami. Object Pascal, Lazarus a nativní Windows rozhraní.

Původní projekt NeuralMt4Chart a jeho koncepce jsou dílem Tomáše Běláka / REMIND.CZ. Rozšíření GPU LSTM vzniklo ve spolupráci s AI a používá knihovnu [MQL5GPULibrary_LSTM](https://github.com/RemindCZ/MQL5GPULibrary_LSTM).

![Plovoucí detail živé predikce](docs/preview-floating-live.jpg)

## Možnosti

- Vícevrstvé Dense/BPN, Elman RNN, GRU a LSTM v Pascalu; volitelný výpočet přes CUDA.
- Editor 1–32 skrytých vrstev, 1–512 jednotek ve vrstvě, volba typů a aktivací.
- Genetika může přidávat a odebírat vrstvy, měnit jejich šířku, typ i délku okna; topologii lze také uzamknout.
- Přesný graf šampióna: všechny jednotky, dopředné a rekurentní spoje, paměť LSTM, biasy, zoom a posuv.
- Paralelní učení geneticky odlišných jedinců, elitismus, křížení a mutace.
- Import CSV a MT4 HST, chronologicky oddělený trénink, validace a test.
- Živý přísun z MetaTraderu 5 přes místní datový můstek.
- Historické přepočty modelu, aktuální predikce, přehrávání historie a posuvné vstupní okno.
- Samostatné plovoucí okno F8 s cílovou cenou, mapou vstupů a minutovou stopou odhadů.
- Binární uložení modelu, export výsledků a test mimo učení s náklady.
- Výběr prahu na validační části a jeho pevné použití na testovacích datech.
- Výběr na celé validaci a závěrečné dotrénování šampióna přes všechny tréninkové vzorky; 1–100 úplných průchodů.
- Samostatné dotrénování načteného šampióna bez nové populace.
- Plynulá budoucí projekce SMA/EMA, nastavitelná perioda a horizont 1–256 svíček.
- Export samostatného indikátoru MT5 s vloženou topologií a vahami, včetně modelů trénovaných na GPU.

## Spuštění

Kompletní balíček s EXE je v [Releases](https://github.com/RemindCZ/NeuralMt4Chart/releases).
Rozbal archiv a spusť `bin/NeuralMT4chart.exe`. Aplikace se otevře se syntetickou demonstrací.
`NN-Remind-LIVE.cmd` načte přiložený BTCUSD model a otevře živý detail; vyžaduje aktivní MT5 můstek a GPU prostředí uvedené níže.

Pro živá data připoj `mt5/NNRemind_Bridge.ex5` k grafu v MT5 a v aplikaci zvol **Připojit MT5**. Přihlášení zůstává v terminálu. Můstek ani aplikace neodesílají obchodní příkazy.

CPU verze nepotřebuje Python ani FANN DLL. GPU rozšíření vyžaduje 64bitovou aplikaci, NVIDIA GPU, CUDA 13 runtime a Visual C++ x64 runtime. Přiložená GPU DLL je sestavena pro architekturu 86 / RTX 3060. Podrobnosti jsou v [návodu](docs/README.txt).

## Sestavení

Otevři `NeuralMT4chart.lpi` v Lazaru a zvol **Build**. Stačí standardní balíček LCL.

```powershell
.\build.ps1 -LazarusRoot C:\lazarus
.\build.ps1 -LazarusRoot C:\lazarus -Tests -DebugBuild
```

Výstup je `bin/NeuralMT4chart.exe`. Volitelné GPU rozšíření se sestavuje pomocí `build-lstm.ps1`; vyžaduje CUDA toolkit, Visual Studio C++ a CMake.

Ověřené toolchainy: Lazarus 1.6.2 / FPC 3.0.0 pro Win32 a Lazarus 3.0RC1 / FPC 3.2.2 pro Win64. [Protokol ověření](docs/VALIDATION.txt) popisuje kontroly CPU, GPU, dat, přenosu modelů do MT5 i plovoucího okna.

## Význam výsledků

Historická křivka je zpětný přepočet současného modelu, nikoli archiv tehdejších předpovědí. Model odhaduje jeden cílový výnos/close. Krátký přiložený test skutečných dat ověřuje funkčnost integrace; nepřekonal cenovou baseline. Metodika a omezení jsou popsány v [návodu](docs/README.txt).

## Šampión, budoucí MA a MT5

Nastav **Plné průchody šampióna**. Po evoluci se vítězná topologie učí nad každým použitelným oknem tréninkového oddílu, v promíchaném pořadí bez vynechání či opakování uvnitř průchodu. Z dokončených průchodů se ponechá model s nejnižší MSE na celé validaci. Testovací oddíl do učení ani výběru nevstupuje. Pro již načtenou síť použij **Experiment → Dotrénovat aktuálního šampióna**. Data zůstávají v paměti, dávky jsou omezené; velikost historie omezuje dostupná RAM, nikoli nastavení Vzorků/epochu.

V **Predikce / LIVE** přepni **Cenový cíl / MA SMA / MA EMA** a nastav periodu. Zelená ukazuje skutečnou MA; žlutá její budoucí projekci. Síť nadále odhaduje cenu na konci horizontu. Mezi dnešním close a tímto bodem je log-lineární cenový scénář, z něhož se počítá MA spolu se skutečnými historickými cenami. Hladká kubická interpolace prochází těmito body bez překmitů. Nejde o samostatně naučený vícebodový výstup MA ani interval spolehlivosti. Stejná křivka je v okně F8.

**Export → Predikční indikátor MT5** vytvoří jeden `.mq5` soubor s aktuálním zmrazeným modelem a výpočtem SMA/EMA. Zkopíruj jej do `MQL5/Indicators`, otevři v MetaEditoru a stiskni F7. Vzniklý `.ex5` přidej do grafu odpovídajícího trhu a periody. Indikátor nepotřebuje Lazarus, bridge ani GPU DLL; předpovídání běží v MQL5 na CPU. Podporuje i uložené GPU váhy včetně jejich odlišných konvencí bran. U rozpoznaného názvu dat kontroluje symbol a timeframe. Pro brokerský suffix uprav `TrainedSymbol`; změna trhu vyžaduje výslovné `AllowDifferentMarket`.

`IncludeCurrentBar` zapíná průběžný přepočet vznikající svíčky. Vypnutá volba drží poslední uzavřenou svíčku. Historická modrá linka je přepočet současným modelem; budoucí žlutá křivka se mění s novým vstupem. `Instance` musí být odlišné pro více kopií indikátoru v jednom grafu. Časy budoucích bodů jsou odvozené z periody grafu a nepředpovídají uzavírky trhu. Indikátor neodesílá obchodní příkazy. Mechanika přepočtu: [MQL5 OnCalculate](https://www.mql5.com/en/docs/event_handlers/oncalculate).

Výchozí objem je `TICKVOL`. `UseRealVolume` zapni pro model trénovaný na reálném objemu.

![Projekce EMA ve plovoucím detailu](docs/preview-ma.png)

## Topologie

Na kartě **Topologie** zapni vlastní síť a uprav jednotlivé vrstvy. Přepínač **Genetika smí měnit topologii** je ve výchozím stavu zapnutý. Změněná architektura se inicializuje znovu; nezměněný návrh mutace zachová naučené váhy. Kompatibilní jedinci mohou křížit váhy. Výběr stále používá pouze validaci.

Graf přepíná mezi návrhem a skutečným šampiónem. Každý kruh představuje jednu jednotku/buňku, čtverce `h[t−1]` a `c[t−1]` její časové stavy. U GRU/LSTM jeden spoj sdružuje tři/čtyři váhy bran; jejich násobnost je uvedená u vrstvy. Kliknutí zobrazí popis jednotky. Velké sítě automaticky filtrují spoje vybraného uzlu; lze zapnout všechny. Počet parametrů grafu se porovnává se skutečným modelem.

![Topologie šampióna](docs/preview-topology.jpg)

## Modely a ověření

Formát REMIND-NN-3 ukládá váhy binárně s kontrolním součtem a atomickou náhradou souboru. Načítá i dosavadní formáty 1 a 2. GPU přenos vah používá binární rozšíření přiložené DLL; starší DLL zůstává použitelná přes textovou cestu.

V záložce **Test mimo učení** nejprve použij **Najít práh na validaci**, potom **Vyhodnotit test**. Ruční ladění podle již zobrazeného testu ruší jeho nezávislost. [Přehled úprav a formátu souborů](docs/REVIEW-CHANGES.txt).

GitHub Actions ověřuje CPU sestavení s Lazarem 3.0. Kompatibilita s Lazarem 1.6.2 / FPC 3.0.0 je ověřena místním Win32 sestavením; jeho archivní instalátor ze SourceForge není závislostí CI. Lokální GPU sada se spouští `bin/core_tests.exe --gpu --require-binary` z kořene projektu.

## Zdroje a autorství

Aktivní jednotky aplikace jsou v `src/`, testy v `tests/`, MT5 můstek v `mt5/` a připnutý zdroj GPU knihovny v `external/`.
Viz [autorství](AUTHORS.txt) a [licence použitých knihoven](THIRD_PARTY.txt).

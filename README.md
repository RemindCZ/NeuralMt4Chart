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
- Cenové okno 4–1024 svíček: OHLC, cyklický čas a objem; chronologické učení a živý pohled na zpracovávaný vzorek.
- Samostatné plovoucí okno F8 s cílovou cenou, mapou vstupů a minutovou stopou odhadů.
- Binární uložení modelu, export výsledků a test mimo učení s náklady.
- Výběr prahu na validační části a jeho pevné použití na testovacích datech.
- Výběr na celé validaci a závěrečné dotrénování šampióna přes všechny tréninkové vzorky; 1–100 úplných průchodů.
- Samostatné dotrénování načteného šampióna bez nové populace.
- Plynulá budoucí projekce SMA/EMA, nastavitelná perioda a horizont 1–256 svíček.
- Export samostatného indikátoru MT5 s vloženou topologií a vahami, včetně modelů trénovaných na GPU.
- Fourierova vícebodová predikce OHLC4; NN se učí výhradně odhadovat kvalitu celé FT křivky.
- Samostatná historie FT v počtu svíček nebo násobku okna NN, váhování a počet harmonických; zvětšený detail křivky a skóre 0–100.
- Autonomní laboratoř FT / NN kvalita / neuronový výběr TP/SL, celé učební průchody, genetika a obnovitelné checkpointy.
- Tři validační úseky, zátěž nákladů, kontrola propadu, jednorázový závěrečný test a pokračování šampióna na dalších datech.
- Průběžné časové učení: samostatná období pro kvalitu FT, TP/SL, kalibraci, výběr a následující test; nová genetická populace při každém posunu.

## Autonomní strategie

**Experiment → Autonomní strategie / NN TP-SL** otevře nastavení dlouhého běhu. FT tvoří cenovou dráhu, první síť hodnotí její kvalitu a druhá vybírá mezi 18 variantami TP/SL nebo žádnou pozicí. V každé generaci se kombinují úplné učební průchody a genetika. Výběr používá tři časové úseky validace při zvýšených nákladech. Závěrečný test se otevírá samostatně až po uzamčení hledání.

Šampión obsahuje dvě sítě, jejich momentum a časový původ dat. Lze z něj pokračovat na dalších datech nebo exportovat samostatný MT5 indikátor s cenovou křivkou, kvalitou, očekávaným R a TP/SL. Konzole `autotrain.exe` pracuje i bez GUI. Podrobný postup, metodika, větší datové sady a příkazy jsou v [AUTONOMOUS.txt](docs/AUTONOMOUS.txt).

Volba **Průběžná časová okna → Nastavit okna…** zapíná opakované učení pouze z předchozích kalendářních období. Síť TP/SL používá MSE pro odhad průměrného čistého R; samostatná kalibrace opravuje jeho nadhodnocení a přidává rezervu nejistoty. Model může vynechat všechny obchody. Konzole `walkforward.exe` přijímá stejnou uloženou konfiguraci. Export MT5 zachovává kalibraci i rozhodovací práh.

Dokončený vývojový běh EURAUD H1 má 20 následujících testovacích období v letech 2022–2026. Kalibrovaná varianta dosáhla +2,34 % při nákladech 2 bp, ale −3,60 % při 5 bp. V roce 2026 neprovedla žádný obchod. Přesností výnosu nepřekonala konstantní průměr z dřívějšího kalibračního období. Výsledek proto nedokládá spolehlivě ziskovou predikci. Podrobnosti a srovnávací varianty zachovává [protokol ověření](docs/VALIDATION.txt).

## Fourierova křivka a hodnocení NN

Vlevo otevři **Fourier / historie / kvalita…**. Vyber pevný počet svíček (výchozí 512) nebo násobek výchozího okna NN, například **10×**. Nastav počet harmonických, váhování a toleranci chyby. Tlačítko **Použít režim FT** zapne nový režim pro další experiment. Horizont budoucí křivky zůstává samostatnou volbou.

**FT vytváří cenu; NN vytváří pouze skóre kvality.** Při učení se všechna budoucí místa FT křivky porovnávají s následujícími skutečnými OHLC4. Síť dostává dobré i špatné příklady. Skóre NN nemění tvar ani amplitudu FT křivky. Práh přijetí pouze filtruje signál v testu. Na živých datech je skutečná kvalita dosud neznámá a zobrazuje se její odhad.

Křivka v **Predikce / LIVE** a **F8** obsahuje osm výpočtových bodů na svíčku. Plovoucí detail má také zvětšený FT graf s vlastní označenou cenovou osou. Volby SMA/EMA odvozují průměr z Fourierovy cenové dráhy. Samostatný export MT5 obsahuje FT i NN, stejnou křivku a skóre v datovém okně; nepotřebuje DLL. Podrobnosti výpočtu, příznaků, metrik a omezení: [FOURIER.md](docs/FOURIER.md).

![Fourierova křivka a samostatné skóre NN](docs/preview-fourier.png)

## Spuštění

### RFNN Trend H1

[Samostatný indikátor pro BTCUSD a USDJPY](mt5/RFNN/README-Trend.cs.md) zobrazuje živé odhady ceny, vstup, stop a cíl. Síť odhaduje kolísání trhu pro výpočet velikosti simulované pozice. Indikátor neodesílá pokyny k obchodování.

V historickém testu od ledna 2024 do 29. prosince 2026 přineslo 65 obchodů po modelovaných nákladech celkem **+1,50 %**. První dva roky byly ztrátové. [Graf výsledků](mt5/RFNN/trend-results/equity.png) · [Stažení pro MT5](https://github.com/RemindCZ/NeuralMt4Chart/releases/tag/rfnn-trend-v1.0.0)

### RFNN přímo v MetaTraderu 5

Samostatný [RFNN indikátor](mt5/RFNN/README.cs.md) zachovává původní zlaté predikce, modré referenční křivky, šipky, rámeček vstupního okna a tlačítka. V hlavním cenovém grafu navíc kreslí **živou cenovou projekci s cílovým bodem**, která se mění s tickem i při pozastaveném učení. BPN, LSTM, GRU a Elman RNN používají DLL REMIND.CZ; učení běží odděleně od zobrazovaného modelu.

Instalační balíček `.ex5` + zdroje + DLL: [RFNN 2.0.0](https://github.com/RemindCZ/NeuralMt4Chart/releases/tag/rfnn-v2.0.0). [Ověření v MT5](mt5/RFNN/verification/README.md): 108 kontrol bez selhání, kompilace bez chyb a varování.

### Desktopová laboratoř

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

Historická křivka je zpětný přepočet současného modelu, nikoli archiv tehdejších předpovědí. Cenové okno odhaduje OHLC4 cílové svíčky; původní režim odhaduje výnos/close. Krátký kontrolní trénink cenového okna na skutečných datech nepřekonal cenovou baseline. Metodika a omezení jsou popsány v [návodu](docs/README.txt).

## Posuvné cenové okno

V poli **Vstupní okno a cíl učení** zvol **Posuvné OHLC okno / OHLC4**. Výchozí nový experiment má 250 svíček a horizont 13. Okno se posouvá po jedné svíčce od nejstarších dat k novějším, pokračuje mezi epochami a po konci tréninkového oddílu začne znovu. **Oken / epochu** určuje délku evolučního úseku; plné průchody šampióna vždy zahrnují všechna použitelná tréninková okna.

Každá svíčka předá devět vstupů: open, high, low, close, sinus/kosinus denního času, sinus/kosinus dne v týdnu a logaritmický objem. Ceny se škálují pouze podle minima a maxima právě dostupného okna, s rezervou 10 % rozsahu na obou stranách. Cílem je `(open + high + low + close) / 4` svíčky za horizontem. Budoucí cena se do normalizace nedostane a cíl se neořezává na rozsah okna.

Karta **Posuvné okno / učení** sleduje pracovní síť: zelený rám vymezuje vstup, žlutá ukazuje odhad před úpravou vah a bílý kříž skutečný tréninkový cíl. Mapa pod grafem obsahuje skutečné vstupy sítě. Přepínač **Sledovat zpracovávané okno** zastaví pouze sledování, nikoli učení. Zobrazení se obnovuje po skupinách oken, aby nebrzdilo výpočet. Stejné vstupy používají historie, živý přísun, F8 i export do MT5.

Starší `.rnn` si zachovávají pět původních příznaků a původní cíl. Pro převod na nový vstup je nutné vytrénovat nový model. Uložený model sám určuje svůj režim, nezávisle na nastavení příštího experimentu.

![Posuvné okno během učení](docs/preview-window.jpg)

## Šampión, budoucí MA a MT5

Nastav **Plné průchody šampióna**. Po evoluci se vítězná topologie učí nad každým použitelným oknem tréninkového oddílu bez vynechání či opakování uvnitř průchodu. Cenové okno postupuje chronologicky; původní výnosový režim pořadí promíchává. Výběr porovnává původního šampióna i všechny dokončené průchody na celé stejné validaci. Horší ani shodný výsledek původní model nenahradí. Testovací oddíl do učení ani výběru nevstupuje. Pro již načtenou síť použij **Experiment → Dotrénovat aktuálního šampióna**. Data zůstávají v paměti, dávky jsou omezené; velikost historie omezuje dostupná RAM, nikoli nastavení Oken/epochu.

**Deník** zaznamenává výsledek každé generace, validační MSE před dotrénováním, každý úplný průchod a konečný výběr. Průchod **0** znamená ponechání původního šampióna. Souhrn rozlišuje provedené průchody a checkpoint, který byl skutečně vybrán; ukazuje délku běhu i počty učebních a validačních oken. Skill a cenová baseline jsou uvedeny přesněji, takže velmi malé záporné výsledky nezmizí za hodnotou `0,0 %`. Validace nadále probíhá po každé evoluční epoše na celém oddílu, což může při malém počtu učebních oken tvořit velkou část výpočtu.

Graf učení má dvě samostatné stupnice. U cenových modelů trénink ukazuje polovinu MSE v normalizovaném výstupu sítě; validace používá MSE logaritmického výnosu děleného tréninkovou směrodatnou odchylkou. V režimu FT jde o učební chybu logitu kvality a validační MSE skóre 0–1 proti průměru z tréninku. Jejich výšky nelze přímo srovnávat. Přehled šampióna uvádí dokončené průchody zvlášť od přijatého checkpointu.

CSV testu obsahuje neprolínající se obchodní okamžiky po zadaném horizontu. Celkové predikční metriky v aplikaci vyhodnocují všechna způsobilá testovací okna. `actual_log_return` je cenový výsledek horizontu (v cenovém a FT režimu budoucí OHLC4 vůči současnému close); zisk obchodu se počítá samostatně z dalšího open do budoucího close, se zadanými náklady. FT export má navíc oddělené `nn_ft_quality` a `actual_ft_quality`, práh a nastavení FT. V tomto režimu jsou MSE, skill a klasifikace metrikami kvality FT, nikoli odhadu ceny NN.

V **Predikce / LIVE** přepni **Cenový cíl / MA SMA / MA EMA** a nastav periodu. Zelená ukazuje skutečnou MA; žlutá její budoucí projekci. V původních cenových režimech síť odhaduje cenu na konci horizontu. Mezi dnešním close a tímto bodem je log-lineární cenový scénář, z něhož se počítá MA spolu se skutečnými historickými cenami. Hladká kubická interpolace prochází těmito body bez překmitů. Nejde o samostatně naučený vícebodový výstup MA ani interval spolehlivosti. **FT režim místo tohoto scénáře používá celou Fourierovu křivku; NN ji cenově neupravuje.** Stejná křivka je v okně F8.

**Export → Predikční indikátor MT5** vytvoří jeden `.mq5` soubor s aktuálním zmrazeným modelem a výpočtem SMA/EMA. Zkopíruj jej do `MQL5/Indicators`, otevři v MetaEditoru a stiskni F7. Vzniklý `.ex5` přidej do grafu odpovídajícího trhu a periody. Indikátor nepotřebuje Lazarus, bridge ani GPU DLL; předpovídání běží v MQL5 na CPU. Podporuje i uložené GPU váhy včetně jejich odlišných konvencí bran. U rozpoznaného názvu dat kontroluje symbol a timeframe. Pro brokerský suffix uprav `TrainedSymbol`; změna trhu vyžaduje výslovné `AllowDifferentMarket`.

`IncludeCurrentBar` zapíná průběžný přepočet vznikající svíčky. Vypnutá volba drží poslední uzavřenou svíčku. Historická modrá linka je přepočet současným modelem; budoucí žlutá křivka se mění s novým vstupem. `Instance` musí být odlišné pro více kopií indikátoru v jednom grafu. Časy budoucích bodů jsou odvozené z periody grafu a nepředpovídají uzavírky trhu. Indikátor neodesílá obchodní příkazy. Mechanika přepočtu: [MQL5 OnCalculate](https://www.mql5.com/en/docs/event_handlers/oncalculate).

Výchozí objem je `TICKVOL`. `UseRealVolume` zapni pro model trénovaný na reálném objemu. `ShowSlidingWindow` zobrazí vstupní obdélník a cílový bod; při nových datech se posouvají s výpočtem. Nový cenový model má stejnou lokální normalizaci a OHLC4 cíl jako Lazarus.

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

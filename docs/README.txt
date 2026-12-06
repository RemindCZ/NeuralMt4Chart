NN-REMIND 0.9.5 / NEURAL MARKET LABORATORY
Tomáš Bělák / remind.cz
=====================================

Původní projekt NeuralMt4Chart a jeho koncepce: Tomáš Bělák / REMIND.CZ.
Rozšíření GPU LSTM vzniklo ve spolupráci s AI. Viz AUTHORS.txt.

Desktopová laboratoř evoluce neuronových sítí nad časovými řadami. Jeden
experiment porovnává různé topologie a délky paměti, současně učí několik
jedinců a jejich predikce konfrontuje s dalšími daty. Object Pascal / Lazarus.
Aktivní zdrojové jednotky jsou v src/.

SPUŠTĚNÍ
--------
Spusť bin/NeuralMT4chart.exe. Jádro běží lokálně bez instalace, FANN DLL,
Pythonu nebo webových služeb. Ve výchozím stavu zobrazí
jasně označenou syntetickou historii. Ta obsahuje naučitelnou periodickou složku
a slouží ke kontrole aplikace, nikoli jako doklad předpovídání skutečného trhu.

1. Otevři CSV nebo HST, případně ponech demonstraci.
2. Vyber rodinu, počet jedinců, vlákna, historii a skryté neurony.
3. Spusť populaci. Pauza zachová celý běh, Stop zachová nejlepší validační síť.
4. V záložce Populace / DNA prohlédni genotypy a mapu vah šampiona.
5. Po dokončení vyber práh na validaci, pak vyhodnoť Test mimo učení.
   Neměň práh podle již zobrazeného testu. Výsledky lze exportovat do CSV.
6. Ulož šampiona do .rnn. Soubor obsahuje váhy, topologii, seed,
   horizont, původ dat a normalizační konstanty. Lze jej opět načíst pro predikci.
   CPU modely ukládají také momentum; GPU checkpoint ukládá váhy bez stavu Adam.

Nový experiment začíná novou populací. Načtení .rnn obnovuje jediný model pro
predikci/test, nikoli rozběhnutou evoluci celé populace. Nastavení experimentu
se ukládá do workbench.ini vedle EXE. Tabulka dat stránkuje po 500 řádcích.

ÚPLNÉ DOTRÉNOVÁNÍ ŠAMPIÓNA
--------------------------
Plné průchody šampióna: 1–100, výchozí 5. Po evoluci se vítězná topologie
učí na VŠECH použitelných oknech tréninkového oddílu. Cenový režim postupuje
chronologicky po jedné svíčce, původní výnosový režim pořadí promíchá.
Každý průchod je bez opakování a bez vynechání vzorků. Rychlost učení se
sníží na desetinu rychlosti vítěze. Validační hodnocení používá všechny
přípustné počátky, nikoli řídký výběr. Původní šampión se nejprve vyhodnotí
na stejných validačních oknech jako nové průchody. Nahradí jej pouze model
s přísně nižší MSE. Horší ani shodný výsledek původní checkpoint nepřepíše.
Experiment → Dotrénovat aktuálního šampióna použije načtenou síť bez nové
populace, její topologii, horizont a uložené normalizační konstanty.
Zachovej odpovídající trh/periodu. K učení slouží pouze prvních 60 % dat.
Testovací oddíl se při výběru ani tréninku nepoužívá. GPU vyhodnocení běží
v paměťově omezených dávkách. Historie samotná zůstává v RAM.
Stavový řádek ukazuje průchod a počty vzorků; funguje Pauza i Stop.
Stop uprostřed průchodu ponechá nejlepší dosud vyhodnocený checkpoint,
včetně původního šampióna. .rnn ukládá počet úplných průchodů
vybraného checkpointu a počet vzorků v jednom průchodu.

Deník zachycuje každou generaci, MSE před dotrénováním, výsledky jednotlivých
průchodů a konečné MSE. Skill má čtyři desetinná místa, MSE osm a vedle ní
je cenová baseline. Údaj vybraný průchod 0 znamená původního šampióna.
Počet provedených průchodů je samostatný; např. dokončeno 5/5, vybrán 1.
Uložený model s údajem po 1 úplném průchodu tedy neznamená, že zbývající
čtyři průchody nebyly provedeny. Délka běhu zahrnuje i čekání na pauze.
Souhrn počítá skutečně učená okna a okna dokončených validací. Přerušená
validace se do součtu nezapočítá. Zprávy se neztrácejí mezi obnovami GUI.

POSUVNÉ CENOVÉ OKNO
-------------------
Vstupní okno a cíl učení: Posuvné OHLC okno / OHLC4. Výchozí nový běh
má 250 svíček a horizont 13; délku lze nastavit od 4 do 1024 svíček.
Každé okno má vlastní měřítko cen: min(low) až max(high), rozšířené
o 10 % rozsahu na každé straně. Použijí se pouze svíčky uvnitř vstupu.
Devět příznaků na svíčku, od nejstarší po nejnovější:
  open, high, low, close v lokálním měřítku;
  sinus a kosinus času dne (v minutách), sinus a kosinus dne v týdnu;
  ln(1+objem) dělený maximem ln(1+objem) uvnitř okna (nejméně 1).
Cíl je OHLC4=(open+high+low+close)/4 svíčky za horizontem. Použije stejné
měřítko jako vstup, ale neořezává se; smí ležet mimo rozsah okna.

Učení posouvá okno po jedné svíčce a pokračuje mezi epochami. Po dosažení
konce tréninku začne znovu. Oken/epochu určuje délku evolučního úseku;
plný průchod šampióna navštíví všechna použitelná tréninková okna.
Karta Posuvné okno / učení ukazuje pracovní síť a odhad před úpravou vah,
zelený vstupní rám, bílý kříž skutečného cíle a devět řad vstupní matice.
Při evoluci sleduje první pracovní síť, při dotrénování pracovní klon
šampióna. Není to nezávislé hodnocení. Vypnutí Sledovat zpracovávané okno
zastaví pouze obnovování grafu. Snímky vznikají po skupinách oken.

Historie, živá data, F8 i export MT5 používají stejný výpočet. V MT5
ShowSlidingWindow zapíná vstupní obdélník a cílový bod. Posouvají se spolu
s aktuálním výpočtem; IncludeCurrentBar určuje použití vznikající svíčky.
REMIND-NN-3 s FeatureVersion=2 ukládá cenový režim. Starší modely zachovají
původní vstup i výstup; změna režimu vyžaduje novou síť a nové učení.

MA PROJEKCE A SAMOSTATNÝ INDIKÁTOR MT5
------------------------------------
Predikce / LIVE → Zobrazení predikce: Cenový cíl, MA/SMA, MA/EMA.
Perioda MA 1–5000, horizont modelu 1–256 svíček. Zelená je skutečná MA;
žlutá plynulá budoucí projekce. EMA se inicializuje SMA první úplné periody.
Síť odhaduje jeden cenový cíl: OHLC4 nebo close podle vstupního režimu.
Mezi aktuálním close a cílem použijeme
log-lineární cenovou dráhu a z ní počítáme MA spolu s pozorovanými close.
Kubická interpolace prochází body MA, je plynulá a nepřekmitává.
Mezilehlé body nejsou samostatné předpovědi NN; nejsou intervalem jistoty.
F8 používá stejnou křivku; v režimu MA se změna v bp počítá od současné MA.

Export → Predikční indikátor MT5 uloží jeden .mq5 s vahami i topologií.
Soubor patří do MQL5/Indicators. Otevři jej v MetaEditoru a stiskni F7;
vznikne .ex5. Přidej indikátor do grafu odpovídajícího trhu a timeframe.
Inference běží v MQL5 na CPU; nepotřebuje Lazarus, bridge ani CUDA DLL,
ani když byl model trénován na GPU. Zdroj obsahuje přesné odlišné layouty
a rovnice CPU/GPU (zejména GRU reset-before/reset-after a pořadí bran LSTM).
Display a MAPeriod nastavují režim. IncludeCurrentBar určuje průběžnou
nebo uzavřenou svíčku. UseRealVolume zapni pouze pro model trénovaný
na reálném objemu; výchozí je tickový objem jako v exportu MT5 TICKVOL.
HistoryBars určuje počáteční rozsah zpětného přepočtu. Pro více indikátorů
v jednom grafu nastav odlišné Instance. Rozpoznaný název dat nastaví
TrainedSymbol a TrainedPeriod; brokerský suffix uprav v TrainedSymbol.
AllowDifferentMarket je výslovný souhlas s použitím na jiném trhu/periodě.
Budoucí časy jsou pravidelné kroky periody bez kalendáře uzavírek trhu.
Indikátor pouze kreslí a počítá; neodesílá obchodní příkazy.
Viz https://www.mql5.com/en/docs/event_handlers/oncalculate

IMPLEMENTACE SÍTÍ
----------------
BPN: zploštělé časové okno, jedna skrytá tanh vrstva, lineární výstup.
Elman RNN: tanh stav, vstupní a rekurentní váhy, lineární výstup posledního stavu.
GRU: update/reset gates, kandidátní tanh stav, lineární výstup posledního stavu.
Stav začíná nulou v každém okně. BPTT prochází celé okno; mimo okno není paměť.
Optimalizace: SGD s momentem a globálním oříznutím normy gradientu na 5.
Modely předpovídají OHLC4 cílové svíčky nebo původní log-výnos/close.
Nejde o generátor kompletních budoucích OHLC svíček.

Literatura ke GRU:
Cho et al. (2014): https://arxiv.org/abs/1406.1078
Chung et al. (2014): https://arxiv.org/abs/1412.3555

Genotyp určuje rodinu, délku okna, počet neuronů, rychlost učení, momentum a seed.
Jedinci mají oddělené váhy, stav i generátor náhody. TThread workers učí různé
jedince současně, maximálně podle nastaveného počtu vláken. UI získává zamčené
snímky výsledků; nikdy nečte síť během aktualizace jejích vah.

Po dokončení generace se zachovává nejlepší čtvrtina. Potomci vznikají výběrem
z lepší poloviny, křížením kompatibilních sítí a mutací vah/learning rate.
Topologická mutace může změnit okno, velikost vrstvy a ve smíšeném režimu rodinu;
potomek začíná novými vahami jen tehdy, když se topologie skutečně změnila. Šampion se archivuje nezávisle na populaci.
Při stejné konfiguraci a datech je CPU seed reprodukovatelný bez ohledu na počet
workerů. Cenové okno prochází trénink postupně; původní režim vzorky losuje
pouze uvnitř trénovacího oddílu. Výsledek GPU
se může nepatrně lišit podle GPU, ovladače a pořadí operací s plovoucí čárkou.

PREDIKCE / LIVE
---------------
Modrá křivka je zpětný přepočet současného modelu na zobrazené historii.
Není to archiv tehdy vydaných předpovědí. Žlutý úsek spojuje cenu u kurzoru
s odhadem ceny za zadaný počet svíček. Šedé svíčky v přehrávání ukazují, co
následovalo; do vstupu predikce se nedostanou. Nezávislé vyhodnocení patří
do záložky Test mimo učení, nikoli do této přehledové vizualizace.

Posuvník vybírá okamžik v historii. Přehrát historii posouvá kurzor rychlostí
4 svíčky za sekundu. Přepínač Zobrazit posuvné okno zvýrazní vstupní svíčky
a zobrazí matici skutečných normalizovaných vstupů: čas ve sloupcích,
devět příznaků cenového režimu nebo pět původních příznaků v řádcích.
Pouze původní režim potřebuje předchozí svíčku před oknem jako referenci
pro první výnos a změnu objemu. Síť dostává vždy přesně délku okna kroků.

F8 nebo Zobrazení → Plovoucí detail predikce otevře samostatné okno.
Velký cenový detail sleduje stejný model a zdroj jako hlavní pohled. Při MT5
ukazuje nejnovější data; v režimu historie odpovídá vybranému okamžiku.
Lze jej přesunout na jiný monitor, měnit jeho velikost a připnout Vždy navrchu.
Vlastní přepínač Posuvné okno současně zapíná zvýraznění historie a matici
normalizovaných vstupů. Zavření detailu ponechá laboratoř i učení v chodu;
další F8 detail opět otevře. Uzavření laboratoře ukončí obě okna.

Cílová cena je bodový odhad. Pravá část grafu zvětšuje jeden predikční
horizont; zářící spojnice neznamená odhad mezilehlých cen. Změna v bp se
počítá od ceny vstupní svíčky, v režimu MA od současné MA. Čas cíle udává
konec cílové svíčky v časové zóně dat. Hodiny PC jsou označené samostatně.
Odečty odhadu uchovávají nejvýše 240 skutečně pozorovaných změn za posledních
60 sekund od otevření okna, v paměti. Při změně modelu nebo zdroje se stopa
vymaže. Kruh rámuje výstup sítě v bp; nezobrazuje pravděpodobnost úspěchu.
Neaktuální přísun je označen i v tomto okně.

MT5: zkopíruj mt5/NNRemind_Bridge.ex5 do MQL5/Experts datové složky terminálu
a připoj jej k požadovanému grafu. Zdroj mq5 je přiložen pro MetaEditor.
V Lazarusu otevři Predikce / LIVE a Připojit MT5. Výchozí společná složka:
  %APPDATA%\MetaQuotes\Terminal\Common\Files\NNRemind
Pro více terminálů/grafů současně nastav každému můstku jiný InpFolder
a v aplikaci vyber odpovídající složku. Do jedné složky smí zapisovat jeden EA.

Můstek předává uzavřenou historii a odděleně vznikající svíčku a BID/ASK.
Soubory nahrazuje přes dočasné názvy. Interval je 250 ms, historie se obnoví
při uzavření svíčky. LIVE znamená připojený terminál, soubor mladší 6 sekund
a tick mladší 15 sekund. Zastavený přísun se označí jako neaktuální; poslední
graf zůstane zobrazen. Víkend nebo zavřený trh může mít staré kotace.

Historie MT5 → učení zmrazí uzavřené svíčky do samostatné tréninkové množiny.
Pak spusť populaci. Živý přísun během učení pokračuje do samostatného náhledu.
Včetně vznikající svíčky zapíná průběžný odhad, který se s každým tickem mění.
Takový vstup má neúplný objem/rozsah; učení je na uzavřených svíčkách, takže
průběžný odhad má jiný charakter než odhad po uzavření. Vypnutím volby se
počítá pouze z uzavřených svíček. Načtený model musí odpovídat trhu a periodě.

Můstek ani Lazarus neodesílá obchodní příkazy. Přihlášení řeší terminál.
Hesla nejsou součástí programu ani modelu. Požaduje se alespoň 400 svíček.

Volitelné spuštění s konkrétním pracovním pohledem:
  NeuralMT4chart.exe --data=C:\data\BTCUSD.csv --model=C:\models\btc.rnn --live --prediction-window
Při mezerách v cestě uzavři celý argument --data=... nebo --model=... do uvozovek.
Samotný přepínač --prediction-window otevře detail i bez živého můstku.
--projection=sma nebo --projection=ema a --ma-period=20 zvolí MA pohled.
NN-Remind-LIVE.cmd načte přiloženou BTCUSD ukázku, model a otevře živý detail.

ROZŠÍŘENÍ GPU LSTM
------------------
LSTM používá přímo MQL5GPULibrary_LSTM od RemindCZ, C ABI DN_* a CUDA.
Zdroj: https://github.com/RemindCZ/MQL5GPULibrary_LSTM
Základ: commit 1c36d029aa5a7be82fe29930cacd2373c69cae55, ABI verze 20300.
Přiložený zdroj přidává binární rozšíření vah verze 1; viz REVIEW-CHANGES.txt.
MIT licence a její oznámení jsou přiložené. Viz external/ a THIRD_PARTY.txt.

Vyber LSTM / RemindCZ CUDA nebo smíšenou populaci se všemi čtyřmi rodinami.
Každý jedinec má vlastní DLL handle, váhy, CUDA stream a cuBLAS kontext.
Vstup je okno x 5 nebo 9 příznaků, jedna LSTM vrstva, lineární výstup. AdamW,
minibatch 32, clipping 5, nulový weight decay. Genetika umí mutaci a křížení
kompatibilních vah. Nová topologie se inicializuje ze seedu. Kopie, mutace
a načtení checkpointu obnovují váhy; optimalizátor GPU začíná znovu.

GPU vyžaduje 64bit EXE, NVIDIA GPU, odpovídající ovladač, CUDA 13 runtime
(cudart, cuBLAS, cuBLASLt, cuRAND) a Visual C++ x64 runtime. DLL leží vedle EXE;
runtime se hledá nejprve vedle EXE, potom v CUDA_PATH/bin/x64 nebo CUDA_PATH/bin. Přiložená DLL byla
sestavena pro architekturu 86 (RTX 3060). Bez GPU lze používat CPU rodiny.
32bit sestavení obsahuje stejné rozhraní, GPU rodina oznámí požadavek na x64.

Znovusestavení DLL: Visual Studio 2022 C++, CUDA toolkit a CMake.
  .\build-lstm.ps1 -CudaArchitecture 86
Pro jiné GPU zvol příslušnou compute capability. Volba se týká pouze rozšíření.

DATA A METODIKA
---------------
CSV: tabulátor, čárka nebo středník; DATE + TIME nebo DATETIME; OPEN, HIGH, LOW,
CLOSE; volitelně TICKVOL/VOLUME/VOL a SPREAD. Hlavičky s < > jsou podporované.
Datum YYYY.MM.DD nebo YYYY-MM-DD. Desetinná tečka. Časy se nepřevádějí mezi zónami.
HST: binární MT4 v400 (44 bajtů/svíčka) nebo v401 (60 bajtů/svíčka).
Nejméně 400 svíček; pro velká okna/horizonty je potřeba více. Časy musí být
vzestupné a jedinečné, ceny kladné a OHLC konzistentní. Chybné řádky se hlásí.

Původní výnosový režim používá pět příznaků z dokončených svíček:
  log(close / previous close), tělo / previous close, rozsah / previous close,
  log((volume+1)/(previous volume+1)), poloha close uvnitř rozsahu minus 0.5.
První tři se škálují odchylkou trénovacích výnosů, objem vlastním trénovacím
měřítkem. Vstupy se omezí na [-8,8]. Cíl je log(close[t+h]/close[t]) / priceScale.

Oddíly jsou chronologické 60 % TRAIN / 20 % VALIDATION / 20 % TEST.
Každý vstup i cílový horizont musí ležet ve svém oddílu; přes hranice se okna
nepřenášejí. Původní scaler se odhaduje výhradně z TRAIN; cenový režim používá
lokální vstupní okno. Pro porovnatelné MSE se oba výstupy převedou na log-výnos
a vydělí uloženou odchylkou TRAIN. Train loss zůstává ve výstupních jednotkách
sítě, jeho velikost proto není přímo srovnatelná s validační MSE.
Graf tyto veličiny kreslí ve dvou oddělených pásech s vlastními stupnicemi.
Trénink je průměrem populace, během úplných průchodů chybou dotrénovávané
sítě; validace ukazuje nejlepší aktuální síť, během průchodů kandidáta.
Populace používá společnou
validační oblast danou maximální možnou délkou okna. Validační výběr používá
VŠECHNY přípustné počátky, stejně jako závěrečné testovací metriky.
Grafický náhled může zobrazovat méně bodů; výběr sítě tím není ovlivněn.
Baseline je nulový log-výnos (poslední známá cena).
Skill = 1 - MSE_model / MSE_baseline. Kladné číslo překonává tuto baseline.
Přesnost směru sama o sobě neříká, zda strategie po nákladech vydělává.

TESTOVACÍ OBCHODY
----------------
Signál vzniká po close. Vstup je na následujícím open, výstup na close po h
svíčkách. Obchody se nepřekrývají, používá se kapitál 10 000 bez páky. Long/short
vzniká až při překročení uživatelem nastavených nákladů plus prahu. Náklady v bp
(1 bp = 0.01 %) pokrývají celý round-trip, včetně spreadu, provize a skluzu;
neodvozují se automaticky ze sloupce SPREAD, jehož jednotka závisí na brokerovi.
Jde o barový výzkumný simulátor, bez tickových fillů, swapů, marginu a order booku.
CSV obsahuje čas signálu/vstupu/výstupu, predikci, skutečný cíl modelu, stranu,
vstupní a výstupní cenu, náklady a equity. Přidané sloupce input_mode
(0=původní výnos, 1=cenové OHLC okno), window_bars, horizon_bars,
threshold_bps a model_id určují použitý model a pevný rozhodovací práh.
actual_log_return je výnos ke skutečnému cíli modelu, tedy OHLC4 nebo close.
Simulovaný obchod má vždy vstup na dalším open a výstup na budoucím close;
realizovaný obchodní výnos se proto může od actual_log_return lišit.
CSV zahrnuje neprolínající se okamžiky po h svíčkách, včetně vynechaných
obchodů se side=0. Celkové testovací MSE a skill v aplikaci používají všechna
přípustná okna, proto se nemusí rovnat metrikám spočteným jen z CSV.
Kapitál i výběr prahu se počítají v Double bez zaokrouhlení jednotlivých
výnosových faktorů na Single.

Opakované ladění podle testu ruší jeho nezávislost. Pro závěrečné rozhodnutí
je třeba odložené období a následná dopředná validace. U načteného modelu nelze
nezávislost zaručit jen podle názvu souboru; rozhoduje původní trénovací historie.

SESTAVENÍ
---------
Projekt vyžaduje jen standardní balíček LCL. Není nutná instalace starých
plotpanel, lazplotfunction, FANN, SynEdit ani TAChart balíčků původního projektu.

Lazarus IDE: otevři NeuralMT4chart.lpi a dej Build. Výstup: bin/NeuralMT4chart.exe.
app.res je součást projektu; app.rc a app.manifest dovolují jeho obnovu.

PowerShell z kořene projektu:
  .\build.ps1 -LazarusRoot H:\lazarus
  .\build.ps1 -LazarusRoot H:\lazarus -Tests -DebugBuild
  .\build.ps1 -LazarusRoot G:\lazarus -OutputFolder bin\win32-cpu

Build script používá vlastní výstupní složky a explicitní cesty k RTL/LCL.
Nemění instalaci Lazarusu ani jeho globální konfiguraci. To je důležité pro
přesunuté starší instalace s neplatnými absolutními cestami v fpc.cfg.
Starší i386 a novější x86_64 instalace se vybírá podle dostupného překladače.
Zdroj používá Object Pascal a API dostupná v generaci Lazarus 1.x / FPC 3.0.

TESTY
-----
tests/core_tests.lpr je konzolová sada: numerická kontrola všech parametrů
gradientu BPN/RNN/GRU, konvergence na malém problému, oddělení dat, import,
serializace a souběžná genetická populace včetně pauzy a zastavení. Dále
čerstvost můstku, soulad snímků historie/kotace a odmítnutí cizí cesty.
  bin\core_tests.exe --gpu
přidá skutečné CUDA učení, klonování, checkpointy, mutace a souběh LSTM.
tests/live_probe.lpr ověřuje připojený demo můstek, učí LSTM a zaznamená
20 skutečných živých predikcí. Vyžaduje x64 a aktivní demo datový přísun.
NeuralMT4chart.exe --smoke spustí malý celý experiment v GUI, vyhodnotí test,
zapíše smoke-results.txt a smoke-holdout.csv vedle EXE a ukončí se.
Výsledky konkrétního ověření jsou v docs/VALIDATION.txt.

KÓD
---
src/rf_types.pas       společné typy a lokální generátory náhody
src/rf_data.pas        data, CSV/HST, oddíly a příznaky
src/rf_network.pas     dopředný průchod, gradienty, SGD, modelový soubor
src/rf_population.pas  vlákna, koordinátor, evoluce, zamčené snímky
src/rf_analysis.pas    zmrazený test a barový obchodní simulátor
src/rf_charts.pas      nativní GDI grafy, topologie, mapa vah
src/rf_main.pas/.lfm   desktopové ovládání
src/rf_stream.pas      MT5 protokol a stáří kotací
src/rf_lstm.pas        DLL adaptér a genetické operace nad LSTM checkpointem



VLASTNÍ TOPOLOGIE A EVOLUCE
Karta Topologie (nebo dvojklik na graf šampióna v laboratoři):
- 1 až 32 skrytých vrstev; 1 až 512 jednotek v každé vrstvě.
- Typ každé vrstvy: Dense/BPN, Elman RNN, GRU nebo LSTM.
- Dense a CPU RNN: tanh, sigmoid, ReLU, linear, leaky ReLU.
- GRU a LSTM: sigmoidové brány a tanh kandidát, pevná definice buněk.
- CUDA RNN/GRU/LSTM: tanh; CUDA Dense: linear, tanh, ReLU, sigmoid.
- Pořadí vrstev lze měnit šipkami, přidávat a odebírat tlačítky.
- Čistá Dense síť používá celé zploštěné okno (okno × 5 vstupů).
  Smíšená/rekurentní síť zpracovává sekvenci s 5 nebo 9 příznaky na krok;
  všechny skryté vrstvy předávají sekvenci, lineární hlava čte poslední krok.
- Vstup: devět lokálních cenových příznaků nebo pět původních výnosových.
  Výstup: normalizovaná OHLC4 cena nebo logaritmický výnos za horizont.
  Editor nastavuje skryté vrstvy, bez skip spojů.
- Výchozí volba Genetika smí měnit topologii povoluje změnu šířky,
  přidání/odebrání vrstvy, změnu typu/aktivace a délky okna (4–1024).
  Po vypnutí se architektura nemění; dále se učí a mutují váhy.
- Jedinec s jinou architekturou začíná s novými vahami. Křížení vah
  probíhá pouze mezi shodnými architekturami. Elita zachovává model.
- Limit: 16 777 216 parametrů na model. Paměť a čas rostou s populací,
  velikostí vrstev a délkou sekvence; počet pracovníků nastav podle PC.
- Modely se ukládají do REMIND-NN-3 s textovou hlavičkou a binárními vahami.
  Dosavadní REMIND-NN-1 a -2 se nadále načítají. Viz REVIEW-CHANGES.txt.

GRAF SKUTEČNÉHO MODELU
Přepínač Šampión / Návrh jasně odděluje uložený model od výchozího návrhu.
Každá jednotka má samostatný kruh; nic se nekrátí na osm neuronů.
Rekurentní h[t-1] má úplnou matici spojů, LSTM c[t-1] pouze odpovídající
paměťový spoj. Jedná se o jeden časový krok se sdílenými vahami v sekvenci,
nikoli rozbalení všech časových kroků do samostatných kopií sítě.
U GRU spoj sdružuje 3 váhy (z,r,n), u LSTM 4 (i,f,o,g), jak uvádí graf.
Bias je zobrazen jako konstanta 1. GPU GRU má navíc oddělené biasy kandidáta
(reset-after), h=(1-z)*h_prev+z*n; CPU používá reset-before,
h=z*h_prev+(1-z)*n. Tyto konvence nejsou přímo zaměnitelné. Paměťové spoje nemají vlastní váhu.
Počet parametrů grafu se kontroluje proti modelu při zobrazení šampióna.
Zoom 25–200 %, vodorovný i svislý posuv, kliknutí na jednotku pro podrobnosti.
Nad 12 000 spoji je výchozí filtr spojů vybraného uzlu; přepínač Všechny spoje
zpřístupní úplné zapojení. Filtr je vždy označený. Všechny uzly zůstávají.
Převzít topologii šampióna nastaví vrstvy, GPU/CPU a délku vstupního okna
pro další experiment. Původní model tím nemění své váhy ani predikce.


NASTAVENÍ PŘI SOUBĚHU OKEN
Nastavení se ukládá najednou při zavření aplikace. Při souběhu instancí
platí poslední dokončený zápis. Zamčený nebo nepřístupný workbench.ini
nezastaví spuštění: program použije výchozí hodnoty a podrobnosti zapíše
do Deníku. Taková instance při zavření zachová původní soubor.

# RFNN pro MetaTrader 5

Pro simulaci vstupů a výstupů na BTCUSD a USDJPY je k dispozici také samostatný [RFNN Trend H1 s deníkem a výsledky testů](README-Trend.cs.md).

Samostatný přepis indikátoru RFNN od Tomáše Běláka / REMIND.CZ. Výpočty sítě zajišťuje **MQL5GPULibrary_LSTM.dll** od REMIND.CZ. Výchozí síť je BPN se dvěma skrytými vrstvami; přepínač `Network` umožňuje také LSTM, GRU a Elman RNN.

## Živý graf a původní vzhled

Původní samostatné okno zůstává: zlaté predikce, tmavě modrá skutečnost a histogram, bílé a červené šipky, velký modrý bod vybraného okna. V cenovém grafu zůstává šedý rámeček vstupních svíček a tlačítka **RUN TRAINING**, **SAVE**, **RESET**, **< / >**.

**V hlavním cenovém grafu je navíc zlatá živá projekce a cílový bod.** Přepočítávají se při novém ticku a na časovači. Síť předpovídá změnu ceny za `FuturePredictionShift` svíček. Spojnice od aktuální ceny k cílovému bodu je geometrická projekce k jedné předpovědi; není to samostatná předpověď každého mezikroku. Čas cíle za pravým okrajem grafu používá nominální délku svíčky, protože budoucí obchodní přestávky nejsou známy.

- `IncludeCurrentBar=true`: náhled z právě vznikající svíčky, který se s tickem mění.
- `IncludeCurrentBar=false`: vstup končí poslední uzavřenou svíčkou.
- `ShowLiveOnChart`: zobrazení projekce v hlavním grafu.
- `PriceHistoryBars`: počet minulých cenových projekcí v hlavním grafu; `0` je vypne. Tenká tečkovaná zlatá historie je **nový výpočet uloženým snímkem modelu**. Každý průchod historie používá stejné váhy; po dokončení se může obnovit novějším modelem. Živý cílový bod mezitím používá nejnovější dokončený model.
- Tlustší zlatá křivka spodního okna zachovává predikce zachycené za běhu. Starší historii do tohoto archivu dodatečně nevymýšlí. Archiv je v paměti dané instance a při opětovném připojení začíná znovu.
- Tlačítka `< / >` posouvají zkoumané okno. Hlavní živá projekce stále sleduje současnost. Tlačítko **INPUT WINDOW** zapíná rámeček.
- `XDIST`, `YDIST` určují pozici původního panelu. Pro více indikátorů na jednom grafu je nastavte odlišně.

Zapněte v MT5 **Posunutí grafu / Chart shift**, aby cílový bod v budoucnosti měl místo napravo od poslední svíčky. Indikátor nemění barvy ani nastavení vašeho cenového grafu.

## Instalace

1. V MT5 otevřete **Soubor → Otevřít složku dat**.
2. Složku `MQL5/Indicators/RFNN` z distribučního ZIPu zkopírujte do stejné cesty v datové složce terminálu.
3. Přiloženou `MQL5GPULibrary_LSTM.dll` ponechte přímo ve složce tohoto indikátoru vedle `.ex5`. RFNN tak má vlastní kopii správné verze; stará DLL v `MQL5/Libraries` se nepřepisuje.
4. V Navigátoru zvolte **Obnovit**, přetáhněte **RFNN/RFNN_Remind** na cenový graf a povolte tomuto indikátoru import DLL.
5. Bez uloženého modelu stiskněte **RUN TRAINING**. Po prvním dokončeném průchodu se objeví predikce. **PAUSE TRAINING** zastaví další učení; živé predikce pokračují. `AutoTrain=true` spustí učení automaticky při připojení.

Potřebujete 64bitový MT5 a kompatibilní NVIDIA GPU. Přiložený build DLL 2.3.0 používá CUDA 13; její runtime knihovny musí být dosažitelné pro proces MT5. CUDA Toolkit na tomto PC je v `C:\Program Files\NVIDIA GPU Computing Toolkit\CUDA\v13.0`. Po instalaci runtime nebo změně PATH je nutný restart terminálu. Distribuce obsahuje vlastní DLL REMIND.CZ; neobsahuje NVIDIA ovladač ani celý CUDA Toolkit.

Zdroj knihovny: [RemindCZ/MQL5GPULibrary_LSTM](https://github.com/RemindCZ/MQL5GPULibrary_LSTM). Přiložená importní hlavička odpovídá rozhraní `DN_*` verze 2.3.0. Licence knihovny je přiložená zvlášť.

## Učení a model

Každý vstup obsahuje **všech `Inputs` svíček × 5 hodnot**: Open, High, Low, Close a tickový objem. Do DLL jdou chronologicky od nejstarší svíčky po nejnovější. BPN dostává celé okno jako plochý vektor; rekurentní sítě jako časovou sekvenci.

OHLC se normalizuje rozsahem pouze tohoto vstupního okna, objem pomocí `log(1 + tick_volume)`. Učební cíl je `(budoucí Close − vstupní Close) / rozsah okna`. Po predikci se výstup vrací do skutečné ceny a bodů `_Point`. Cíl tréninku vždy končí na již uzavřené svíčce. Budoucí svíčky neurčují normalizaci vstupu.

`BarsTrain` určuje počet trénovacích oken; `0` znamená všechna dostupná. `nn_hidden1` a `nn_hidden2` určují šířky vrstev, druhou vrstvu lze vypnout hodnotou `0`. `LearningRate`, `MiniBatch`, `EpochsPerPass` nastavují GPU učení. `MaxTrainingMemoryMB` omezuje paměť vstupní dávky na CPU; další paměť potřebuje model a jeho GPU pracovní prostor. Při překročení limitu se učení zastaví s vysvětlením, vzorek se potichu nezmenší.

Trénink běží asynchronně. Predikce používá oddělený neměnný model z dokončeného průchodu, takže nerozpracované váhy nevstupují do grafu. `MSEi=0` ponechá zastavení na uživateli; kladná hodnota zastaví učení po dosažení požadované trénovací chyby. Zobrazené MSE je normalizovaná trénovací chyba, nikoli výsledek obchodní strategie.

`TP` je pouze práh šipek v bodech instrumentu. Indikátor neodesílá obchodní příkazy a nenastavuje skutečné TP/SL.

## Ukládání

Modely jsou v `MQL5/Files/Remind_RFNN` (nastavení `Directory`). Jméno zahrnuje `ModelSlot`, symbol, periodu, typ sítě, velikost vstupu, vrstvy a horizont. Do souboru se ukládá i smlouva normalizace, počet dokončených epoch, MSE a datum posledního uzavřeného cíle použitých dat.

- `Load=true` načte odpovídající model při připojení.
- **SAVE** uloží poslední dokončený model, i když zároveň běží další učení.
- `SaveIteration` spouští automatické uložení po daném počtu zpracovaných vzorků; `0` je vypne. Při řádném odebrání indikátoru se uloží poslední dosud neuložený dokončený model.
- Zápis jde přes pracovní soubor a zálohu `.bak`. Neplatný nebo jinak nakonfigurovaný model se odmítne.
- Jeden soubor smí mít právě jednoho zapisujícího vlastníka. Pro nezávislé instance stejné sítě změňte `ModelSlot`.
- **RESET** vytvoří novou síť v paměti. Dříve uložený model zůstane na disku do uložení nového natrénovaného modelu.
- Obnovení modelu načítá topologii a váhy; optimalizátor začíná znovu. Uvnitř nepřerušené relace si další průchody stav optimalizátoru zachovají.

Staré soubory FANN `.NNset` se do této DLL načíst nedají. Je potřeba nové natrénování. Přepis nemá původní datum expirace. Opravené vstupy a normalizace znamenají, že numerické výsledky nejsou totožné s chybně plněným původním vektorem.

## Buffery

| Číslo | Název | Obsah |
|---|---|---|
| 0 | NNHIS1ow | Archiv živých predikcí v bodech; bod 0 je měnící se náhled |
| 1 | FuturePriceLine | Historie přepočtená jedním snímkem modelu v bodech |
| 2 | HIS1 | Skutečná budoucí změna; až po uzavření cílové svíčky |
| 3 | HIS2 | Chyba archivované živé predikce proti skutečnosti |
| 4 | Tline | Bílá šipka při predikci pod −TP |
| 5 | NN-predict | Velký modrý bod právě zkoumaného okna |
| 6 | HILOLine | Volitelná oranžová známá změna za předchozích H svíček |
| 7 | In line | Červená šipka při predikci nad +TP |
| 8 | Target price | Skutečná cílová cena bez grafického posunu; pro `CopyBuffer` |

Křivky 0–4 a 7 jsou graficky posunuté o horizont do budoucna. Pro programové čtení cílové ceny použijte buffer 8; `CopyBuffer(handle,8,0,1,values)` vrací cenu pro právě vznikající vstupní svíčku při `IncludeCurrentBar=true`. Při `IncludeCurrentBar=false` čtěte pozici `1`, tedy `CopyBuffer(handle,8,1,1,values)`. Před prvním natrénováním jsou predikce `EMPTY_VALUE`.

Při použití přes `iCustom` MT5 neposílá indikátoru události časovače. V této situaci RFNN obsluhuje učební frontu také při `OnCalculate`; další krok tedy vyžaduje nový výpočet / tick. Pro samostatné učení i bez ticků připojte indikátor běžně z Navigátoru na graf. Viz [omezení časovačů v MT5](https://www.mql5.com/en/book/applications/timer/timer_ontimer).

## Kompilace a ověření

Otevřete `RFNN_Remind.mq5` v MetaEditoru 5 a stiskněte F7. Obě `.mqh` musí zůstat vedle zdroje. Připravený `.ex5` je v distribuci, pro běžné použití kompilace není nutná.

`tests/RFNN_Smoke.mq5` ve zdrojovém repozitáři ověřuje celé vstupní okno, pořadí dat, objem, nulový rozsah, uzavřené cíle, oddělení budoucnosti od vstupů, skutečné GPU učení čtyř typů sítí, predikci souběžnou s učením, shodu po uložení/načtení a změnu živé projekce po novém ticku. Používá vlastní syntetický symbol `RFNN_CHECK_*`; neprovádí obchody. Trénovatelnost tohoto syntetického vzorku nedokládá predikční schopnost na trhu.

Ověření vydání 2.0.0: **108 kontrol, 0 selhání**, kompilace indikátoru i testu bez chyb a varování. Test navíc ověřuje zachování uzavřených živých předpovědí, samostatný časovač bez nových ticků a jedinou sadu značek po opětovném načtení šablony. Protokol a skutečný snímek testovacího grafu jsou ve složce `verification`.

Pro opakování testu zkompilujte `tests/RFNN_Smoke.mq5` v původním rozložení zdrojů. Jeho `.ex5` a stejnou DLL umístěte do `MQL5/Scripts/RFNN_PortTests`; hlavní indikátor musí být nainstalovaný v `MQL5/Indicators/RFNN`. Spusťte skript z Navigátoru s povoleným importem DLL. Výstupy jsou v `MQL5/Files/RFNN_Smoke`. Skript zavírá pouze své předchozí grafy s prefixem `RFNN_CHECK` a na konci ponechá nový testovací graf otevřený.

Oficiální dokumentace MT5: [událost OnCalculate](https://www.mql5.com/en/docs/event_handlers/oncalculate), [načítání DLL](https://www.mql5.com/en/docs/runtime/imports), [konfigurace spouštění terminálu](https://www.metatrader5.com/en/terminal/help/start_advanced/start).

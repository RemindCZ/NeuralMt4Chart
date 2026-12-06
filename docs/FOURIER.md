# Fourierova predikce / neuronové hodnocení kvality

Režim **Fourier / NN kvalita křivky** má dva oddělené výstupy: cenovou křivku počítá FT, neuronová síť odhaduje její kvalitu. NN cenu neupravuje. Nízké skóre nemění amplitudu ani tvar vykreslené křivky.

## Historie a výpočet

**Fourier / historie / kvalita…** nabízí pevný počet známých svíček 32–32768 nebo násobek výchozího okna NN (například 10×). Násobek se přepočte na konkrétní délku při startu experimentu. Genetické mutace délky NN okna potom délku FT nemění. Horizont 1–256 budoucích svíček je samostatný parametr. Checkpoint i export obsahují skutečnou použitou délku FT.

Výpočet přebírá vážené hledání frekvencí a postupné skládání harmonických ze systému **Fourier-PatternStat Elite / Tomáš Bělák, remind.cz**. Používá cenu OHLC4; větve původního indikátoru pro swingové S/R a samostatná high/low pásma nejsou součástí tohoto režimu. Nejde o FFT s pevnou frekvenční mřížkou. Každá harmonická má frekvenci, sinusovou a kosinusovou složku a posun. Frekvence se hledá iterativně; limit iterací brání nekonečné smyčce. Váhování: rovnoměrné, exponenciální, Hann, Hamming nebo lineární. Výchozí nastavení: 512 svíček, 12 harmonických, exponenciální poločas 240, nejvýše 32 iterací na harmonickou. Lze požadovat až 200 harmonických; skutečný počet je omezen počtem vzorků a zbytkovou amplitudou.

Normalizace používá poslední známou OHLC4 a průměr true range za posledních 14 známých svíček. Fit nikdy nečte svíčku za počátkem predikce. Budoucí hodnoty se získají vyhodnocením harmonických v záporném stáří. Pro vykreslení se harmonické vyhodnocují osmkrát na svíčku; vyšší hustota bodů nevytváří další umělé vlny. Počet harmonických řídí složitost křivky. Hodnota FT v počátku nemusí přesně procházet současným close: jde o aproximaci delší historie.

Koeficienty a budoucí body se počítají jednou pro daný historický počátek a sdílejí se mezi členy populace. Příprava probíhá ve výpočetním vlákně s ukazatelem postupu, pauzou a zastavením mezi okny. Poslední vznikající svíčka se přepočítává. Po načtení jiné historie se cache ruší. Dlouhá historie, mnoho harmonických a vysoký počet iterací mohou přípravu výrazně prodloužit.

## Co přesně NN předpovídá

Pro počátek `t` a horizont `H`:

```
RMSE = sqrt(mean((FT(t+h) − skutečné_OHLC4(t+h))², h=1..H))
q = 1 / (1 + (RMSE / (ATR14(t) × tolerance))²)
```

Zobrazené skóre je `100 × q`. Skóre 50 odpovídá RMSE rovné zvolené toleranci v násobcích tehdy známého ATR. Všech H míst křivky má stejnou váhu. Trénují se dobré i špatné příklady. Přesná skutečná kvalita je známa až po uplynutí celého horizontu; živý údaj je odhad NN, nikoli kalibrovaná pravděpodobnost zisku.

Síť má jeden lineární výstup v prostoru `logit(q)`. Při tvorbě učebního cíle se q omezí na 0,0001–0,9999, aby zůstal logit konečný. Trénink minimalizuje polovinu MSE logitu, dekódování používá sigmoid. Stejná konvence platí pro Pascal i CUDA bez změny rozložení GPU vah. Graf učení má oddělené stupnice: trénink v logitu, validaci ve skóre 0–1. Validační cíl i baseline používají tutéž konečnou konvenci.

Každý krok NN okna obsahuje 16 příznaků:

| Příznaky | Význam |
|---|---|
| 1–9 | OHLC normalizované pouze NN oknem s 10% okrajem, sinus/kosinus času dne a týdne, normalizovaný logaritmus objemu |
| 10 | Historický FT fit v měřítku NN okna |
| 11 | Historické reziduum OHLC4 minus FT, dělené známým ATR |
| 12 | Průběh celé extrapolované FT křivky, rozprostřený přes kroky NN okna, vůči počáteční OHLC4 / ATR |
| 13 | Lokální sklon FT budoucí křivky / ATR |
| 14 | Vážená RMSE fitu na známé historii / ATR |
| 15 | Podíl skutečně použitých harmonických |
| 16 | Dominantní frekvence / π |

FT příznaky vycházejí z jednoho společného fitu v aktuálním počátku. „Budoucí“ příznaky 12–13 jsou extrapolace z minulosti, nikdy skutečné budoucí ceny. Rezidua a průběh jsou omezeny na rozsah ±8; cenová křivka se tím neomezuje.

## Validace a použití

Dělení 60/20/20 zůstává časové. Cíl tréninku nepřesáhne jeho konec. Delší známá FT historie může při validaci zasahovat do předchozího oddílu; to odpovídá dostupným informacím v daném okamžiku. Síť se neučí na validačních ani testovacích cílech. Genetika a závěrečné dotrénování vybírají podle celé validace, test se používá až k vyhodnocení. Výchozí šampión se při dotrénování zachová, pokud žádný průchod validaci nezlepší.

V tomto režimu jsou MSE, MAE a skill metrikami **odhadu kvality FT**. Baseline je konstantní průměr kvality ze všech způsobilých tréninkových oken, uložený v modelu. Skill = `1 − MSE_NN / MSE_baseline`. Klasifikace porovnává odhadnutou a skutečnou kvalitu se stejným pevným prahem. Ani kladný skill nedokládá ziskovost.

Test obchodování bere směr z konce FT křivky a použije jej pouze při skóre NN nad nastaveným prahem, po zohlednění nákladů a cenového prahu. CSV uchovává zvlášť FT výnos, skutečný cenový výsledek, `nn_ft_quality`, `actual_ft_quality`, práh a parametry FT. Cenové sloupce nejsou výstupem NN. Souhrnné metriky kvality hodnotí všechny počátky; obchodní CSV obsahuje neprolínající se okamžiky po H svíčkách.

V **Predikce / LIVE** a **F8** je surová FT křivka, její historické konce a samostatné skóre NN. F8 přidává zvětšenou křivku s označenou vlastní cenovou osou. SMA/EMA jsou průměry odvozené ze známých historických close a budoucích OHLC4 předpovězených FT, s hladkou interpolací mezi jejich body. NN nadále hodnotí původní OHLC4 křivku, ne dodatečnou MA.

Exportovaný `.mq5` obsahuje zmrazené FT nastavení i NN váhy. Žlutá křivka zůstává stejná bez ohledu na skóre. Text ukazuje přijetí nebo podprahové skóre, třetí buffer `NN / FT quality 0-100` zpřístupňuje kvalitu v datovém okně. Nastavení `IncludeCurrentBar` rozlišuje vznikající a uzavřenou svíčku. Indikátor nepotřebuje Lazarus ani GPU DLL a neobchoduje.

Starší modely s FeatureVersion 1 a 2 zůstávají podporované; FT používá FeatureVersion 3. Změna FT historie, harmonických nebo tolerance mění úlohu a vyžaduje nový odpovídající trénink. Vyšší počet harmonických sám o sobě nezaručuje lepší předpověď.

## Ověření implementace

- Numerické gradienty BPN, RNN, GRU a složených CPU sítí také pro 16 FT příznaků.
- Konstantní vstup a nezávisle zadaná sinusovka; husté body proti přímému vyhodnocení harmonických.
- Změna budoucích dat mění pouze cíl, změna staršího FT kontextu ovlivní FT; váhy NN nemění cenu.
- Paralelní učení, train-only baseline, úplné dotrénování, binární checkpoint a filtrování signálů.
- Shoda encoderu, CPU/CUDA inference, cenových a MA křivek mezi Pascalem a exportovaným MQL jádrem.
- Nativní kompilace exportovaného indikátoru v MetaEditoru.

Reprodukovatelnou zkoušku na vlastním CSV spustí `tests/fourier_probe.lpr`. Používá pevné nastavení: 4 jedinci, 4 pracovní vlákna, 2 generace × 3 epochy × 256 oken, NN okno 24, horizont 12, 2 úplné průchody šampióna a seed 2015. Výstupní adresář musí být nový. Zapisuje model, indikátor, všechny testovací kvality a vícebodovou křivku. Výsledky nejsou používány k automatickému ladění podle testu.

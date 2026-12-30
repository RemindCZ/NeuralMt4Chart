# RFNN Trend H1 pro MetaTrader 5

**Tomáš Bělák · [REMIND.CZ](https://remind.cz)**

Indikátor sleduje BTCUSD a USDJPY na hodinových grafech. Po každém ticku mění zlatou projekci. Šipku pro vstup určuje trend uzavřených svíček a první cena nové hodiny. Neuronová síť odhaduje kolísání, ze kterého se počítá velikost pozice a vzdálenost stopu. Indikátor vede simulovaný deník. Neodesílá obchodní příkazy.

[Stáhnout balíček pro MT5](https://github.com/RemindCZ/NeuralMt4Chart/releases/download/rfnn-trend-v1.0.0/RFNN-Trend-H1-1.0.0.zip) · [Výsledky testu](trend-results/audit.json) · [Kontrola na kotacích](trend-results/ticks.json)

## Spuštění

1. V MT5 otevřete **Soubor → Otevřít složku dat**. Z archivu přeneste adresář `MQL5/Indicators/RFNN` do stejné cesty v datové složce. Původní `RFNN_Remind` může zůstat vedle něj.
2. Vedle `RFNN_Trend_H1.ex5` ponechte přiloženou `MQL5GPULibrary_LSTM.dll` verze 2.3.0. Potřebujete Windows x64, NVIDIA GPU a běhové knihovny CUDA 13. Přístup k DLL povolte pouze pro ověřený soubor. Do nastavení obchodování nemusíte zasahovat.
3. V Navigátoru zvolte **Obnovit**. Na samostatné grafy **BTCUSD H1** a **USDJPY H1** přidejte vždy jednu instanci **RFNN → RFNN_Trend_H1**. Přesná jména symbolů jsou součástí nastavení. Na jiných trzích nebo periodách se běžný indikátor nespustí.
4. Výpočet vyžaduje alespoň 2 425 svíček. Pro úplnou historii testu načtěte data od roku 2023 nebo starší. Při kratší historii může první simulovaná pozice začít jinde. Seznam cen a časové pásmo brokera ovlivňují výsledky.

![Nativní graf na syntetických datech, vpravo jsou tři předpovědi](trend-results/preview.png)

Snímek zachycuje funkční zkoušku na umělém symbolu. Výnosy níže vycházejí z odlišných, historických tržních dat.

- **Zlaté body** zobrazují odhady pro dalších 48, 96 a 144 svíček. Spojnice jen propojují tři odhady. Časy na ose jsou posunuté o celé hodiny, takže během víkendů nemusí odpovídat okamžikům budoucích svíček. Tlačítko **LIVE NN** skryje nebo ukáže projekci. Parametr `ReserveSpace` vyhradí pravý okraj. Pokud se poslední bod nevejde, oddalte graf klávesou minus.
- **Bílá a červená šipka** označují dlouhou a krátkou pozici. Modrá čára je vstup, červená stop a zelená cíl. Zlatý bod v historii značí výstup. `WAIT` znamená, že není otevřená simulovaná pozice. Aktuální hodnoty najdete v panelu i při posunu některé čáry mimo viditelnou část grafu.
- **Exposure** je procento části kapitálu přidělené danému trhu. Obě části začínají na 50 % celku a od té chvíle se vyvíjejí samostatně. Nejvýše 75 % aktuální části se používá pro pozici. Cílová ztráta na stopu je nejvýše 0,5 % této části před poplatky a cenovými mezerami.

## Historický test od 1. 1. 2024 do 29. 12. 2026

Na dvou trzích se uzavřelo 65 simulovaných obchodů, z nich 27 v zisku. Konečný stav při počátečních 10 000 jednotkách činil 10 149,70. Největší pokles od předchozího maxima měřený na závěrech hodin dosáhl 3,14 %. Odhad při započtení vnitrohodinových extrémů vyšel na 3,35 %.

| Období | Po modelovaných nákladech | Vyšší náklady |
|---|---:|---:|
| 2024 | −0,77 % | −1,00 % |
| 2025 | −0,48 % | −0,53 % |
| 2026 do 29. 12. | +2,77 % | +2,64 % |
| **Celé období** | **+1,50 %** | **+1,07 %** |

![Denní vývoj kapitálu a obou částí portfolia](trend-results/equity.png)

**Výsledek závisí na BTCUSD a roce 2026.** BTCUSD samostatně získal 5,22 % ve 43 obchodech. USDJPY ztratil 2,23 % ve 22 obchodech. Vyřazení USDJPY po testu by změnilo pravidla podle výsledku. Při vyšších nákladech vyšly kladně jen tři z osmi sousedních nastavení. Ve 10 000 opakováních s náhodným výběrem tříměsíčních bloků se středních 95 % výsledků pohybovalo od −2,42 % do +5,98 %. Tento popis nejistoty nezohledňuje předchozí výběr modelu a trhů. Část dat byla použita již v dřívějších výzkumných pokusech. Historický zisk sám o sobě neprokazuje budoucí ziskovost.

| Další kontrola při stejných pravidlech | Celkový výsledek |
|---|---:|
| Bez úpravy rizika neuronovou sítí | +0,84 % |
| Vstup o hodinu později, jen při navazující svíčce | +0,81 % |
| Vyšší náklady a dvojnásobné financování | +0,58 % |
| Vyšší náklady a dalších 10 bazických bodů na obchod | +0,25 % |

### Ověření na tickové historii

Z [historie kotací MT5](https://www.mql5.com/en/docs/python_metatrader5/mt5copyticksrange_py) se pro intervaly obchodů podařilo zkontrolovat 96 829 324 ticků. V letech 2025 a 2026 bylo pokryto všech 29 obchodů. Pro 36 obchodů z roku 2024 nebyly kotace dostupné. U BTCUSD se v únoru 2026 našly dvě hodiny s kotacemi bez odpovídající svíčky H1. Kontrola bariér zahrnuje i tyto kotace.

Signály zůstaly z H1. Kontrola ověřila první zasaženou bariéru podle Bid, její hodinu a dostupné ceny po prodlevě alespoň jedné sekundy. Nákup se oceňuje na Ask a prodej na Bid. K tomu se odečítá jeden bazický bod a modelované financování. Zátěž přidává 10 bodů na BTCUSD a 3 na USDJPY. Při novém počátečním rozdělení 50 na 50 k 1. 1. 2025 vyšlo do 29. 12. 2026 **+2,37 %**, při zátěži **+2,19 %**. Jde o simulaci dostupných cen. Skutečné plnění příkazů, hloubka trhu a přesné swapy brokera nebyly měřeny.

## Jak vzniká signál

1. Síť Dense 14 → 12 tanh → 4 byla natrénována pomocí knihovny [REMIND.CZ](https://github.com/RemindCZ/MQL5GPULibrary_LSTM) na 39 991 oknech EURAUD H1 v 18 epochách. Nejzazší trénovací cíl končí 31. 12. 2019. Vstupy zahrnují výnosy, odchylky od průměrů logaritmů cen, volatilitu a dvě Fourierovy projekce ze 120 uzavřených svíček se třemi harmonickými složkami.
2. Původní strategie návratu k průměru na EURAUD vydělala při výběru v letech 2020–2023 celkem 2,59 %. [Následný test](trend-results/eur-aud-test.json) od ledna 2024 do 7. 12. 2026 skončil na **−3,21 %**. Tři odhady pohybu nedokázaly snížit chybu proti nulovému výnosu. Čtvrtý výstup snížil střední kvadratickou chybu odhadu logaritmické změny volatility proti nulové změně o 26,51 %. Proto slouží pro řízení rizika. Směrové výstupy slouží jen ke kreslení.
3. Před vyhodnocením portfolia proběhl průzkum více pravidel. V konečném [výběru za roky 2020–2023](trend-results/screening.csv) musel mít trh kladný zátěžový výsledek ve všech osmi nastaveních. Z osmi trhů prošly USDJPY a BTCUSD. Společné nastavení mělo nejvyšší průměrný zátěžový výsledek přes všech osm trhů. [Uložený plán](trend-results/plan.json) uvádí parametry a kontrolní součty.
4. Směr musí souhlasit za 120, 480 a 1 200 uzavřených svíček. Každý logaritmický výnos se dělí odmocninou délky. Absolutní hodnota průměru po vydělení volatilitou za 480 svíček musí být alespoň 2. Vstup je přípustný od 03 do 20 hodin serveru včetně, po navazující hodině a s otevírací mezerou nejvýše poloviny odhadu volatility za 120 hodin.
5. Odhad volatility používá 1,25násobek středního absolutního logaritmického pohybu s minimem 5 bazických bodů. Vzdálenost stopu je odhad za 120 svíček násobený odmocninou 96 a koeficientem `exp(0.5 × clip(y4, −0.7, 0.7))`. Vzdálenost cíle je trojnásobná. Po 96 svíčkách se pozice uzavře na otevření další svíčky. Pro každý symbol může běžet jen jedna pozice. Při dotyku obou úrovní v jedné svíčce má v hodinovém testu přednost stop. Při přeskočení stopu se použije otevírací cena, při přeskočení cíle nejvýše cílová cena.
6. V hodinovém testu se používá Bid a jedna srážka za celý obchod. Základ je větší z minima a součtu jednoho bodu s vyšším spreadem vstupní nebo výstupní svíčky. Zátěž přičítá ke spreadu tři body a uplatní vyšší minimum. Minima v bazických bodech jsou 10 a 20 pro BTCUSD, 2 a 5 pro USDJPY. Každá kalendářní noc stojí dalších 5 bodů na BTCUSD a 1 na USDJPY. Jeden bazický bod odpovídá 0,01 %.

## Kontrola dalších obchodů

Při `RecordPaper=true` zapisuje indikátor pozorované vstupy a výstupy do `MQL5/Files/RFNN_Trend_BTCUSD_H1.csv` a `RFNN_Trend_USDJPY_H1.csv`. Při připojení grafu nevyrobí historické vstupy. Záznam obsahuje modelovou cenu i pozorovaný Bid a Ask. Ponechte oba grafy otevřené po stejné období. Výpadky kotací mohou v deníku chybět.

Pro vyhodnocení spusťte v adresáři balíčku příkaz `python tools/rfnn_paper.py "cesta k MQL5/Files"`. Stačí Python 3.10 nebo novější. Použijí se skutečně zaznamenané kotace v okamžiku události, rezerva jednoho bazického bodu a stejný model financování. Při nespárovaném výstupu, otevřené pozici nebo chybějících obchodech se celkový výnos nevypíše. Souhrn nepozná úplně chybějící obchody z doby, kdy byl terminál vypnutý.

## Reprodukce v repozitáři

Ve složce `mt5/RFNN` je zdroj, EX5 a samostatná kopie vah. EX5 má stejné váhy zabudované. Ve složce `trend-results` jsou [údaje o učení](trend-results/training.json), [denní hodnoty](trend-results/daily.csv) a [17 nativních kontrol](trend-results/native-report.txt). Nativní test používá umělé tickové události v MT5 a ověřuje funkci rozhraní. MetaEditor přeložil indikátor a test bez chyb a varování.

Z kořene repozitáře lze spustit následující příkazy. První kontrola vyžaduje jen Python 3.10+ a NumPy. Pro ostatní je nutný původní export osmi trhů, který není součástí distribuce. Každý soubor má název `SYMBOL_H1_2017_20261230.csv` a jde o tabulátory oddělený výstup `tools/export_mt5_market.py` od 1. 1. 2017 do 30. 12. 2026 bez posledního dne. Vstupní data se ověřují přes SHA-256. Jiný broker nebo opravená historie mohou mít jiné hodnoty.

```powershell
python tests/rfnn_checks.py -v
python tools/rfnn_audit.py runs/EURAUD-H1/history mt5/RFNN/RFNN_Trend.weights mt5/RFNN/trend-results/plan.json runs/RFNN/check
python tests/rfnn_trend_parity.py runs/EURAUD-H1/history build/rfnn-parity
python tools/rfnn_tick_audit.py runs/EURAUD-H1/history runs/RFNN/check --terminal "cesta k terminal64.exe"
python tools/rfnn_tick_report.py runs/RFNN/check runs/RFNN/check/ticks.json
```

Kontrola shody potřebuje Windows, Visual Studio C++, CMake, přiloženou DLL a CUDA. Překládá výpočetní funkce z `RFNN_TrendCore.mqh` přes adaptér pro pole a porovnává je s výpočtem v Pythonu. Ověřeno na 115 309 oknech, 5 531 potenciálních signálech s CUDA a 65 uzavřených obchodech. Největší absolutní odchylka výstupu sítě byla 1,1 × 10⁻⁷. Kontrola kotací potřebuje modul MetaTrader5 a připojený terminál se stejnou historií. Pro nové vykreslení grafu je potřeba Matplotlib a `python tools/rfnn_chart.py mt5/RFNN/trend-results`.

Pro další výzkum lze spustit `tools/rfnn_euraud.py train` s novou výstupní složkou a dvěma chronologicky navazujícími soubory EURAUD. Původní trénink používá data od ledna 2011. Výchozí váhy a pořadí vstupů mají pevný seed, interní míchání v DLL se může lišit. Pro přesné zopakování vyhodnocení slouží uložený model. Otisk programu v původním protokolu EURAUD zachycuje stav před vyčleněním sdíleného simulátoru. Platné otisky pro test portfolia obsahuje `plan.json`.

# WoW Forever AH-analyse

Henter auktionshusdata fra Blizzards WoW: Forever API hver time, gemmer prishistorik og
viser køb/salg-anbefalinger på et dashboard (GitHub Pages).

Standard er **EU · PvP · Alliance**.

## Sådan virker det

1. `.github/workflows/collect.yml` kører to gange i timen (kl. xx:17 og xx:47), så en forsinket eller droppet kørsel fra GitHub ikke giver huller.
2. `wowah/collect.py` henter ét snapshot af dit auktionshus og gemmer for hver vare:
   billigste pris, markedspris (10 % billigste), median, antal udbudt og et estimat af hvor meget der er solgt
   (auktioner der forsvinder før deres tid er gået ud).
3. Historikken ligger på branchen `data` som komprimerede CSV-filer. Branchen har altid kun ét commit,
   så repoet ikke vokser hver time. Timedata gemmes i 16 dage, dagsdata for altid.
4. `wowah/analyze.py` beregner normalpris, udsving, salg pr. dag, pris pr. ugedag/time og
   **køb under** / **sælg over**-priser og skriver dashboardets data.
5. Dashboardet (`site/`) bliver lagt på GitHub Pages.

### Hvordan anbefalingerne regnes ud

- **Normalpris**: medianen af hvad varen er solgt for de seneste 3 døgn. Har den solgt færre end 5 i de 3 døgn,
  bruges alle salg i perioden (dog aldrig højere end det den har været udbudt til de seneste 3 døgn), og har den
  slet ikke solgt, bruges udbudsprisen de seneste 3 døgn. Et prisfald eller en prisstigning der holder, slår
  altså igennem efter cirka halvandet døgn, mens et enkelt billigt døgn stadig tæller som et godt køb.
- **Køb under**: den laveste af (a) de 25 % billigste timer og (b) en pris hvor du tjener mindst 15 %
  efter 5 % AH-gebyr, når du sælger til normalprisen.
- **Sælg over**: den højeste af normalprisen og de 25 % dyreste timer.
- **Køb nu** springer en vare over, når det billige udbud er en mur og ikke et dyk: hvis der efter dit køb stadig
  ligger mere end et døgns salg under normalprisen, og det er over halvdelen af alt der er til salg, er det den
  nye pris (et faldende marked), som du ikke kan købe op. Alt der ligger billigere end din salgspris, tæller også
  med i hvor længe du må vente på at sælge (højst 7 døgn).
- Kun varer der sælger mindst 1 gang om dagen kommer på listerne. Anbefalingerne starter efter ca. 12 timer
  og bliver gode efter 1 til 2 uger, når ugedagsmønstrene har data.

## Opsætning (én gang)

### 1. Tilføj dine Blizzard-nøgler som secrets
Indsæt dem aldrig i koden eller i en chat.

1. Gå til repoet på GitHub → **Settings** → **Secrets and variables** → **Actions**.
2. Under fanen **Secrets** klik **New repository secret**.
3. Name: `BLIZZARD_CLIENT_ID`, Secret: dit Client ID → **Add secret**.
4. Gentag med Name: `BLIZZARD_CLIENT_SECRET` og din Client Secret.

### 2. Slå GitHub Pages til
**Settings** → **Pages** → under *Build and deployment* vælg **Source: GitHub Actions**.

GitHub Pages på et **privat** repo kræver et betalt GitHub-abonnement (Pro). Du kan i stedet gøre repoet
offentligt (**Settings** → **General** → *Danger Zone* → **Change visibility**). Dine nøgler er stadig hemmelige,
fordi de ligger i secrets. Det eneste der bliver offentligt er koden og AH-priserne, som alle i spillet kan se.

### 3. Start første kørsel
**Actions** → **Collect AH data** → **Run workflow**. Derefter kører den selv hver time.
Dashboardets adresse står i Settings → Pages (typisk `https://<brugernavn>.github.io/WoW-AH-Analyzer/`).

### Indstillinger (valgfrit)
Under **Settings → Secrets and variables → Actions → Variables** kan du sætte:

| Variabel | Standard | Betydning |
|---|---|---|
| `REGION` | `eu` | `eu`, `us`, `kr` eller `tw` |
| `RULESET` | `pvp` | Rulesettets navn (fx `normal`, `pvp`, `rp`) eller id |
| `FACTION` | `alliance` | `alliance`, `horde` eller `neutral` (goblin-AH) |
| `HOUSE_ID` | – | Brug et bestemt auktionshus-id, hvis det automatiske valg rammer forkert |

Første kørsel skriver alle rulesets og auktionshuse i loggen, så du kan se hvilket den valgte.

## Shopping-liste og alarmer på telefonen

Skriv de varer du vil købe og din maks-pris i [`watchlist.txt`](watchlist.txt) (filen forklarer formatet).
Ved hver kørsel tjekker collectoren auktionshuset, og når en vare er sat til salg til din pris eller derunder,
får du en push-besked via [ntfy](https://ntfy.sh). Du får én besked pr. fald: en ny kommer først, når prisen har
været over grænsen igen, eller når den falder yderligere 10 %.

1. Installér appen **ntfy** (Android/iPhone) og tryk **+** for at abonnere på et emne. Find selv på et langt,
   tilfældigt navn (fx `wowah-` efterfulgt af 12 tilfældige bogstaver), for alle der kender navnet kan læse beskederne.
2. GitHub → **Settings → Secrets and variables → Actions → New repository secret**: Name `NTFY_TOPIC`, Secret: emnenavnet.
3. Redigér `watchlist.txt` direkte på GitHub (blyanten, også fra telefonen) og tryk **Commit changes**.

Uden `NTFY_TOPIC` står alarmerne kun i kørslens log.

Addonen har også sine egne alarmer, som ikke bruger repoet: fanen **Watchlist** i AH-panelet (*Tilføj vare*,
højreklik en vare i de andre faner, eller `/ahtt watch <shift-klik vare> 80g`), én liste pr. karakter.
`/ahtt ntfy <emne>` vælger ntfy-emnet. Sync-scriptet på PC'en læser listen efter `/reload` eller logout,
tjekker den mod hver ny prisfil og sender selv beskeden til emnet. Det virker kun mens PC'en er tændt,
men kræver intet GitHub-token, så andre kan bruge addonen (se `addon/WoWAHTooltip/Guide.txt`).

## Addon: priser i spillets tooltip

`addon/WoWAHTooltip` er en addon til WoW Forever (Interface 16001), der viser normalpris, billigste pris nu,
køb under / sælg over, salg pr. dag, prisudvikling det sidste døgn, hvad du skal sætte den til salg for,
bedste ugedag og time at købe og sælge, og en dom øverst (KØB, SÆLG NU, SÆLG PÅ AH, SÆLG TIL VENDOR, SKRALD ...) når du holder musen over en vare.
Den følger de samme regler som dashboardet: ingen anbefalinger på gråt skrald, og varer som en vendor sælger
billigere bliver markeret i stedet for anbefalet.

Addons kan ikke hente noget fra internettet. Derfor skriver `wowah/addon_export.py` dataene som
`data/WoWAHData.lua` på dashboardet, og et lille PowerShell-script på din PC henter filen hver 30. minut
til addonens `Data.lua`. Spillet læser den når du logger ind eller skriver `/reload`.

1. Kopiér mappen `addon/WoWAHTooltip` til `World of Warcraft\_forever_\Interface\AddOns\`.
2. Dobbeltklik `AddOns\WoWAHTooltip\sync\Installer sync.cmd`. Den henter data med det samme og starter
   en skjult baggrundsopdatering, som også starter når Windows starter.
3. I spillet: `/ahtt` viser status, `/ahtt off` og `/ahtt on` slår tooltip-linjerne fra og til.
   `/ahtt enchant 81` sætter dit enchanting-niveau (items der kræver mere får ikke DISENCHANT), `/ahtt enchant` fjerner det.
   `/ahtt kort` viser kun dom, priser og salgspris (hold Shift for alt), `/ahtt lang` viser alt igen.

Disenchant: for grønne, blå og lilla våben og rustninger beregnes hvad materialerne er værd på AH efter gebyr
(`wowah/disenchant.py`, efter item level, våben eller rustning og kvalitet, tjekket mod hvad spillere faktisk har fået i Forever). Tooltippen viser værdien og materialerne og siger
DISENCHANT, når det giver mere end både AH og vendor. Dashboardets køb kan også være "køb og disenchant".

Faste data holdes opdateret af collectoren: vendorpriser, opskrifter og Forevers item level/krævet level/type
tjekkes på Wowhead hver uge, navne og tooltips hentes igen hver 30. dag, og en gang om ugen sammenlignes
disenchant-tabellen med WoW Forever-guiden. Ændrer den sig, opretter collectoren et GitHub-issue (du får en mail).

Når du åbner auktionshuset, kommer et panel frem ved siden af med fanerne **Køb nu**, **Sælg nu**, **Flip** og
**Disenchant** (samme lister som dashboardet, højst 150 pr. fane). Klik på en vare for at søge efter den på AH
(Auctionators søgning hvis den er installeret). Scroll for flere.
Panelet har samme størrelse som AH-vinduet og faner i bunden. Klik på en kolonneoverskrift for at sortere
(klik igen for at vende rækkefølgen). Træk i vinduet for at flytte det; `/ahtt panel nulstil` sætter det tilbage.
Fluebenet *Kun det jeg har råd til* på Køb nu, Flip, Disenchant og Sniper skjuler varer, der koster mere end guldet
på karakteren, og regner antal og profit for det, du kan købe (`/ahtt råd` slår det til og fra).
På Køb nu viser det kun køb til videresalg, hvor du har råd til alt, der ligger under normalprisen lige nu:
i Forever kommer der hele tiden nye billige opslag, så prisen kommer ikke op af sig selv.
Panelet har samme størrelse som AH-vinduet og faner i bunden. Klik på en kolonneoverskrift for at sortere
(klik igen for at vende rækkefølgen). Træk i vinduet for at flytte det; `/ahtt panel nulstil` sætter det tilbage.
Fluebenet *Kun det jeg har råd til* på Køb nu, Flip, Disenchant og Sniper skjuler varer, der koster mere end guldet
på karakteren, og regner antal og profit for det, du kan købe (`/ahtt råd` slår det til og fra).
På Køb nu viser det kun køb til videresalg, hvor du har råd til alt, der ligger under normalprisen lige nu:
i Forever kommer der hele tiden nye billige opslag, så prisen kommer ikke op af sig selv.
Derudover:
- **Sniper**: *Scan hele AH* (højst hvert 15. min) finder opslag under 60 % af normalprisen (`/ahtt snipe 50`
  ændrer grænsen) eller under vendorprisen, sorteret efter fortjeneste.
- **Crafting**: opskrifter med overskud for dine fag og niveauer (`/ahtt fag alle` viser alle). Hold musen over for
  materialerne, klik for at søge efter dem på AH (som indkøbsliste i Auctionator).
- **Post**: varerne i din taske, som analysen kender. *Scan* tjekker AH live, og prisen bliver billigste konkurrent
  minus 1c, dog aldrig under 80 % af normalprisen eller under hvad en vendor betaler (så sættes den til normalpris).
  *Post næste* sætter én vare op pr. klik (24 timer). Spillet kræver et klik pr. opslag.
- **Cancel**: dine aktive auktioner. *Scan* finder dem, der er underbudt, *Annuller næste* annullerer én pr. klik.
- **Regnskab**: køb og salg fra AH-posten (gemmes når du åbner postkassen), resultat pr. vare og netto for
  i dag, 7 og 30 dage. `/ahtt panel` viser eller skjuler panelet.
- **Watchlist**: dine telefon-alarmer (se ovenfor). Højreklik fjerner en vare.

*Hent nye priser* øverst i panelet indlæser de nyeste data fra sync-scriptet (spillet kan kun læse nye filer ved
reload, så knappen er det samme som `/reload`). Titlen viser hvor gamle dataene er. *Scan hele AH* på Sniper-fanen
opdaterer desuden "billigst nu" og antal til salg i tooltips og faner uden reload.

Ved postkassen kommer et lille vindue: *Åbn al AH-post* tager penge og varer fra alle AH-breve (og gemmer dem i
regnskabet først), og *Handelsvarer til <alt>* lægger op til 12 handelsvarer i et brev til din alt (`/ahtt alt Navn`),
som du så sender.

### Professions-vinduet

Knappen ved minimappen (eller `/ahprof`) åbner et vindue, hvor du vælger et fag:

- **Leveling**: den billigste vej fra dit skill til 300. For hvert skill-point vælges den opskrift, der giver point
  billigst (materialer til AH-normalpris eller vendorpris minus vendorprisen for det du laver; gul/grøn regnes med
  Classic-chancen for et point). Opskrifter med cooldown bruges ikke. *Medtag opskrifter du kan købe* tager også
  vendor- og AH-opskrifter med og lægger deres pris til.
- **Tjen penge**: profit pr. craft og pr. dag (AH-salg efter cut), med filter for kendte eller alle opskrifter.

Klik på en linje for materialer og hvor du lærer opskriften (træner, vendor med faktion og pris, drop med %, quest).
Addonen ser hvilke opskrifter du kender, når du har åbnet dit fag-vindue én gang. Opskriftsdata ligger i
`Recipes.lua`, bygget af `wowah/recipe_export.py` fra en Wowhead-udtræk i `wowah/recipes_forever.json.gz`
(Wowhead afviser scripts, så udtrækket laves i en browser).

Sync-scriptet holder også selve addonens kode opdateret fra dashboardet (`addon/` på GitHub Pages).
Ny kode bruges efter `/reload`.

`Fjern sync.cmd` stopper baggrundsopdateringen. Loggen ligger i `sync\sync.log`.

## Køre lokalt

```bash
python3 -m unittest discover -s tests       # tests
python3 tests/simulate.py /tmp/sim           # fyld med simulerede testdata og byg dashboardet
cd /tmp/sim/site && python3 -m http.server   # åbn http://localhost:8000
```

Kræver kun Python 3.11+ (ingen pakker).

## Bemærk
- Forever-API'et er ikke officielt dokumenteret og kan ændre sig. Collectoren prøver flere kendte stier.
- Salgstal er estimater: en annulleret auktion ligner et salg.
- Varenavne hentes fra Blizzard, og fra auctionhouse.fyi når Blizzard ikke kender varen.

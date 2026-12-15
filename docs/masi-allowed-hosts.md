# masi: the hosts it may contact

Which hosts masi may reach, the four places that decide it, and why each host of the chart's list is on it. The host
table is held to the list by CI (`.woodpecker/allowed-hosts-doc.sh`): a host in `masiService.http.allowedHosts` that the
table does not name, or a row the list does not hold, fails the build. **Adding or removing a host, or a source that
starts or stops using one: change the list and this table in the same commit.**

## The four layers

| layer | where | what it does | environments |
|---|---|---|---|
| the chart's list `masiService.http.allowedHosts` | platform `helm/schnappy/values.yaml` (rendered as `MASI_HTTP_ALLOWED_HOSTS`) | masi refuses, before DNS, every host not named here - exact names, no suffix match; each refusal is counted per source (the Sources page shows it: "hosts refused") | **test** (`schnappy-test`), and any environment that does not override it |
| production's override | infra `clusters/production/schnappy-production-apps/values.yaml`, `masiService.http.allowedHosts: ["*"]` | any public host: a new source needs no entry (the operator, 2026-10-19; plan 104 PR 1, masi #124 / e0dc51a - an older masi image reads `*` as a literal host) | **production** |
| masi's URL validator | masi `UrlValidator` | refuses internal addresses (private, loopback, link-local, CGNAT) whatever the list says | all |
| the pod's egress policy | platform `helm/schnappy/templates/network-policies.yaml` (masi → public internet) | 80/443 to `0.0.0.0/0` except 10/8, 172.16/12, 192.168/16, 169.254/16, 100.64/10 | all |

So in production only the last two bound masi; the list below is what **test** may reach. Rows production gained since
2026-10-19 (198 employer feeds, 2026-11-12: Ashby 86, Greenhouse 48, Teamtailor 31, Lever 21, BambooHR 4, others 8) reach
hosts this list mostly does not name - in test such a row is refused and counted.

## The chart's list

| host | used by (source key, or the collector) |
|---|---|
| `cv.ee` | `cvee` - the board's search API |
| `www.cv.ee` | `cvee` - a posting's page |
| `cvpro.ee` | `cvpro` |
| `jobs.kuehne-nagel.com` | `ats:kuehnenagel` |
| `apply.careers.microsoft.com` | `ats:microsoft` (Eightfold) |
| `jobs.ericsson.com` | `ats:ericsson` (Eightfold) |
| `teliacompany.wd3.myworkdayjobs.com` | `ats:telia` (Workday) |
| `www.tootukassa.ee` | `tootukassa` |
| `bolt.eu` | `bolt` |
| `avaandmed.ariregister.rik.ee` | `ariregister`, `ariregisteraruanded`, `ariregisterpeople` - the register's open-data dumps |
| `itl.ee` | `itl` |
| `www.tehnopol.ee` | `tehnopol` |
| `api.smartrecruiters.com` | every `ats:*` row of vendor SmartRecruiters - the collector's API base |
| `boards-api.greenhouse.io` | every `ats:*` row of vendor Greenhouse - the collector's API base |
| `api.lever.co` | every `ats:*` row of vendor Lever - the collector's API base |
| `api.ashbyhq.com` | every `ats:*` row of vendor Ashby - the collector's API base |
| `jobs.swedbank.com` | `ats:swedbank` |
| `luminorbank.teamtailor.com` | `ats:luminor` |
| `starship.teamtailor.com` | `ats:starship` |
| `fractory.teamtailor.com` | `ats:fractory` |
| `comodule.teamtailor.com` | `ats:comodule` |
| `careers.datel.ee` | `ats:datel` |
| `careers.milrem.com` | `ats:milrem` |
| `careers.pactum.com` | `ats:pactum` |
| `www.helmes.com` | `teamdash:helmes` - the employer's site |
| `helmes.teamdash.com` | `teamdash:helmes` - the TeamDash job pages behind it |
| `cyber.ee` | `teamdash:cybernetica` - the employer's site |
| `cyber.teamdash.com` | `teamdash:cybernetica` - the job pages behind it |
| `jobs.bigbank.eu` | `teamdash:bigbank` - the employer's site |
| `bigbank.teamdash.com` | `teamdash:bigbank` - the job pages behind it |
| `www.tehik.ee` | `teamdash:tehik` - the employer's site |
| `tehik.teamdash.com` | `teamdash:tehik` - the job pages behind it |
| `lhv.teamdash.com` | `teamdashlanding:lhv` |
| `sisugroup.teamtailor.com` | `ats:sisugroup` (detected from a MeetFrank apply link, 2026-10-19) |
| `lendurai.teamtailor.com` | `ats:lendurai` (detected from a MeetFrank apply link, 2026-10-19) |
| `apply.workable.com` | every `ats:*` row of vendor Workable - the collector's API base |
| `salv.jobs.personio.de` | `ats:salv` (Personio) |
| `ridango.bamboohr.com` | `ats:ridango` (BambooHR; `ats:cybers`, `ats:piletilevi`, `ats:stebby` are on their own subdomains, not listed) |
| `api.meetfrank.com` | `meetfrank`, `meetfrankpeople` - the public GraphQL API |
| `ncfailid.emta.ee` | `emta` - the Tax and Customs Board's quarterly company figures (a Nextcloud share) |
| `s3.pilw.io` | `places:ee` - the Land and Spatial Development Board's EHAK zips (settlements, municipalities, counties, with boundaries) |
| `download.geonames.org` | `places:ee` - GeoNames' file, for Estonia's former settlement names (its postal codes before the address file) |
| `gisco-services.ec.europa.eu` | `places:eu` - Eurostat's NUTS regions with boundaries and LAU municipalities (GISCO, © EuroGeographics, non-commercial use) |
| `geoportaal.maaruum.ee` | `addresses:ee` - the Land and Spatial Development Board's official address file (`sihtnumbrid.zip`: every valid address, its postcode and point); `places:ee` - the same file, for each place's postal codes (`addressesUrl`) |
| `data.gov.lv` | `places:lv` - the State Land Service's address register (VZD, CC BY 4.0): the portal's package listing (`packageUrl`) and the files it names - novadi, towns, parishes, villages, streets, building addresses (142 MB), their history and centroids; `register:lv` - the Register of Enterprises' `register.csv` (129 MB, CC0) and the State Revenue Service's file of the taxes companies paid (`vidUrl`, 46 MB, CC0): two files a month, keyless |
| `atom.cuzk.cz` | `places:cz` - ČÚZK's dataset ATOM feed that names the month's RÚIAN address file (`atomUrl`) |
| `vdp.cuzk.gov.cz` | `places:cz` - ČÚZK's RÚIAN files (CC BY 4.0): the addresses' zip (63 MB, every address's PSČ), the units' state and history files (`unitsUrl`, `historyUrl`) |
| `data.bev.gv.at` | `places:at` - BEV's address register extract (CC BY 4.0): the current one (`registerUrl`, 118 MB zip, published twice a year - Gemeinden, Ortschaften, every address's postcode) and the oldest archived one (`historyUrl`, 2016-04-01, for former names) |
| `www.statistik.at` | `places:at` - Statistik Austria's OGD layers (CC BY 4.0) on its WFS: the politische Bezirke (`bezirkeUrl`, 26 MB with boundaries) and the Ortschaft centroids (`pointsUrl`) |
| `www.data.gouv.fr` | `places:fr` - the Code officiel géographique's record (`cogRecordUrl`), listing each year's files (INSEE's folder changes every year) |
| `www.insee.fr` | `places:fr` - INSEE's COG files (Licence Ouverte): the communes, départements, events and code-name pairs since 1943 of the newest year |
| `data.laposte.fr` | `places:fr` - La Poste's Base officielle des codes postaux (`postalUrl`, Licence Ouverte, 4 MB): postcodes and a point a commune |
| `data.public.lu` | `places:lu` - the data.public.lu records of ACT's register (CACLR), BD-Adresses and limadmin (`caclrRecordUrl`, `addressesRecordUrl`, `boundariesRecordUrl`), listing each week's files (the folder changes every week) |
| `download.data.public.lu` | `places:lu` - ACT's files (CC0): the register's zip (2 MB - communes, localités, quartiers, every building's postcode), BD-Adresses (28 MB - every address's LAU2 and point), limadmin (1.2 MB - the cantons and LAU2 codes) |
| `maps.vdl.lu` | `places:lu` - the Ville de Luxembourg's quartier polygons (`quartiersUrl`, CC BY, "© Ville de Luxembourg", 0.3 MB) |
| `address.gov.mt` | `places:mt` - the Address Registrar's Government Registers API (CC BY 4.0, keyless JSON): the regions, local councils and localities (`regionsUrl`, `councilsUrl`, `localitiesUrl`, 15 KB in all) |
| `haleconnect.com` | `places:mt` - the Local Government Division's INSPIRE local council units (`unitsUrl`, a WFS's GeoJSON, 4.6 MB, CC BY 4.0): each council's LAU code and boundary |
| `metais.slovensko.sk` | `places:sk` - the MetaIS basic codelists (CC BY 4.0): CL000024 okresy, CL000025 municipalities, CL010141 municipality parts (keyless CSV downloads) |
| `rageo.minv.sk` | `places:sk` - the Ministry of Interior's address register WFS (`addressesUrl`, CSV, CC0): every address's postcode, municipality, part and point, in pages of 1,000,000 rows (two, 207 MB) |
| `opendata.cbs.nl` | `places:nl` - CBS's OData tables (CC BY 4.0): the gemeenten of the year with their province (86247NED, 0.8 MB) and every gemeente since 1830 with its dates (37230ned's RegioS) |
| `service.pdok.nl` | `places:nl` - the Kadaster's BAG extract (`lvbag-extract-nl.zip`, Public Domain Mark): its woonplaatsen and address members read by HTTP range out of the 3.7 GB zip, never downloaded whole |
| `api.pdok.nl` | `places:nl` - the Kadaster's gemeente boundaries (BRK bestuurlijke gebieden, OGC API Features, 27 MB GeoJSON) |
| `www.ine.es` | `places:es` - INE's street register (callejero, CC BY 4.0): the national zip (50 MB - every municipio and entidad singular by its 11-digit code, with postcodes), twice a year. Its server sends no intermediate certificate |
| `api-features.ign.es` | `places:es` - IGN's populated places (OGC API Features, CC BY 4.0): núcleos and other places, with points |
| `statbel.fgov.be` | `places:be` - Statbel's REFNIS codes (municipalities, arrondissements, provinces, regions, with history) and the statistical sectors (sub-municipalities) |
| `opendata.bosa.be` | `places:be` - BOSA's BeST addresses (CC BY 4.0): three regional zips (231 MB - every address's postcode, municipality and point) and the postal streets (Wallonia's parts of municipality) |
| `eteryt.stat.gov.pl` | `places:pl` - GUS's TERYT full files by POST (TERC units, SIMC localities, WMRODZ kinds) |
| `stat.gov.pl` | `places:pl` - GUS's TERYT-to-KTS table (`tablica_kts-teryt_<year>.xls`): each gmina's LAU code |
| `opendata.geoportal.gov.pl` | `places:pl` - GUGiK's PRG address points (16 voivodeship zips, 593 MB in all - every address's postcode, locality and point) |
| `avoindata.prh.fi` | `register:fi` - the Finnish Patent and Registration Office's open data API (YTJ, CC BY 4.0): every company's business ID, name, form, status and address (`all_companies`, one zip) |
| `data.gov.ro` | `places:ro` - data.gov.ro's CKAN search for INS's newest SIRUTA record, and its CSV (CC BY 4.0): every județ, UAT, locality and sector of Bucharest with its postcode |
| `services-eu1.arcgis.com` | `places:ro` - ANCPI's administrative units on ArcGIS Online (CC BY 4.0), paged by OBJECTID in WGS 84: a point inside each UAT and sector |
| `www.istat.it` | `places:it` - ISTAT's comuni workbook, 2021 localities and sub-municipal areas (CC BY 4.0) |
| `www.anagrafenazionale.interno.it` | `places:it` - ANPR's archive of comuni since 1861 (CC BY 4.0): dated renames and suppressions |
| `indicepa.gov.it` | `places:it` - IndicePA's bodies (CC BY 4.0): each comune's town hall CAP (only the code and CAP columns are read) |
| `api.stat.fi` | `places:fi` - Statistics Finland's classification service (CC BY 4.0): kunnat, maakunnat, their names, language and NUTS of the run's year |
| `stat.fi` | `places:fi` - Statistics Finland's yearly municipality change notes (the successors of mergers since 2017) |
| `geo.stat.fi` | `places:fi` - Statistics Finland's Paavo postcode areas (WFS, CC BY 4.0): a point inside each place |
| `www.posti.fi` | `places:fi` - Posti's postcode files (PCF, BAF; free to redistribute with its terms and the download date) |
| `kartta.hel.fi` | `places:fi` - the City of Helsinki's districts (WFS): their names and boundaries |
| `www.dst.dk` | `places:dk` - Statistics Denmark's classifications and workbook (free, "Kilde: Danmarks Statistik") |
| `api.statbank.dk` | `places:dk` - Statistics Denmark's StatBank tables: parishes, urban areas, postcodes by municipality |
| `assets.vlaanderen.be` | `places:be` - Flanders' 2025 municipality merger tables (no licence stated) |
| `geoportal.dgu.hr` | `places:hr` - DGU's INSPIRE administrative units and addresses, ATOM zips read by HTTP range (Otvorena dozvola): every county, JLS and settlement, the settlements' postcodes |
| `www.ksh.hu` | `places:hu` - KSH's gazetteer workbook (CC BY 4.0): every settlement, its járás, county and postcodes |
| `ipi.eprostor.gov.si` | `places:si` - GURS's spatial units, house numbers and their history since 1995, WFS (CC BY 4.0) |
| `ec.europa.eu` | `places:cy` - Eurostat's LAU list (the newest year's workbook): Cyprus's 2024 reform codes |
| `eservices.dls.moi.gov.cy` | `places:cy` - the Department of Lands and Surveys' administrative units, ArcGIS MapServer (CC BY 4.0) |
| `data.gov.cy` | `places:cy` - data.gov.cy's postcodes per community and their LAU mapping (CC BY 4.0) |
| `www.nsi.bg` | `places:bg` - NSI's EKATTE register and its history of names (NSI licence 2.0, NSI credited) |
| `www.destatis.de` | `places:de` - Destatis' municipality directory (GV-ISys) and its yearly change workbooks |
| `daten.gdz.bkg.bund.de` | `places:de` - BKG's GN250 geographic names (dl-de/by-2-0): the parts of municipalities |
| `sgx.geodatenzentrum.de` | `places:de` - BKG's download service that serves GN250's file (dl-de/by-2-0) |
| `www.statistics.gr` | `places:gr` - ELSTAT's settlement register and its 2021 settlement points |
| `www.arcgis.com` | `places:ie` - ArcGIS Online's portal: the CSO and Tailte Eireann layers' items (CC BY 4.0) |
| `www.dgterritorio.gov.pt` | `places:pt` - DGT's CAOP page, naming the newest edition (CC BY 4.0) |
| `geo2.dgterritorio.gov.pt` | `places:pt` - DGT's CAOP files and GeoServer (a new freguesia's point) (CC BY 4.0) |
| `www.scb.se` | `places:se` - SCB's municipality list and code key (CC0) |
| `geodata.scb.se` | `places:se` - SCB's geodata WFS: the tatorter of each edition (CC0) |
| `vardefulla-datamangder.bolagsverket.se` | `register:se` - SCB's bulk file of every organisation (`scb/scb_bulkfil.zip`, CC0), served by Bolagsverket's valuable-datasets site |
| `opendata.cro.ie` | `register:ie` - the Companies Registration Office's open data portal (CC BY 4.0): the company records file (`companies.csv.zip`) |
| `nl-ams-1.linodeobjects.com` | `register:ie` - the object store the CRO's download link redirects to (a signed URL to its own bucket); a shared store, reached only through the CRO's redirect |
| `opendata.csu.gov.cz` | `register:cz` - the Czech Statistical Office's open data: the register of economic subjects file (`soubory/od/od_org03/res_data.csv`, asked gzipped). Licence not confirmed: ČSÚ's terms page could not be read (2026-12); the data is credited to the Czech Statistical Office (ČSÚ), Register of Economic Subjects (RES), https://opendata.csu.gov.cz/soubory/od/od_org03/res_data.csv. Contacts for the licence: michal.cigas@csu.gov.cz, martin.cerny@csu.gov.cz |
| `www.registrucentras.lt` | `places:lt` - Registrų centras' address register (CC BY 4.0): counties, municipalities, elderships, settlements, every address's postal code (57 MB), the abolished settlements (`/aduomenys/?byla=<file>`) |

# Magacin

Lokalna web aplikacija za evidenciju više magacina. Radi na Windows računaru uz ugrađeni Windows PowerShell i SQLite; Node, Python i internet veza za rad aplikacije nisu potrebni.

## Pokretanje

- Opcionalno, pokretanje Magacina pri prijavi na Windows računar omogući pokretanjem `Start-Magacin-Auto.ps1`. Skripta dodaje ili koristi Windows stavku pokretanja koja skriveno pokreće lokalni server i otvara aplikaciju u podrazumevanom pregledaču.

1. Pokreni `Start-Magacin.ps1` u PowerShell-u.
2. Ako se pojavi upozorenje Windows Defender Firewall-a, dozvoli pristup samo na privatnoj mreži.
3. Prvi put otvori prikazanu `https://` adresu i unesi jednokratni kod iz PowerShell prozora da napraviš administratorski nalog.
4. Pre prvog korišćenja na telefonu, otvori prikazani HTTP link za `magacin-ca.cer`, instaliraj sertifikat kao pouzdani CA, pa otvori `https://` adresu aplikacije i prijavi se administratorskim nalogom.

Ako Windows blokira skriptu, u PowerShell-u pokrenutom iz foldera aplikacije koristi:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Start-Magacin.ps1
```

Server radi na portu `8765` i ne zahteva administratorske privilegije. Prvo podešavanje je zaštićeno jednokratnim kodom prikazanim samo u PowerShell prozoru servera. Aplikacija koristi HTTPS, a obični HTTP zahtevi se preusmeravaju na HTTPS; izuzetak je preuzimanje javnog CA sertifikata. Sertifikat se generiše lokalno, a njegov privatni ključ ostaje na računaru servera. Koristi aplikaciju samo na pouzdanoj privatnoj mreži i dozvoli pristup serveru samo na privatnoj mreži kroz Windows Firewall. Baza i njene SQLite journal datoteke čuvaju se u folderu `data\`; zatvaranjem prozora servera ne brišu se podaci.

### Instalacija CA sertifikata na telefonu

Sertifikat preuzmi preko HTTP linka koji server ispiše, pre nego što otvoriš HTTPS adresu. Instalacija omogućava telefonu da veruje lokalnom sertifikatu servera, pa se kamera uživo može koristiti u pregledaču.

- **Android:** otvori preuzeti `magacin-ca.cer` i izaberi instalaciju sertifikata kao CA sertifikata (putanja u podešavanjima zavisi od proizvođača; obično je „Bezbednost“ → „Šifrovanje i akreditivi“ → „Instaliraj sertifikat“ → „CA sertifikat“). Potvrdi zaključavanje ekrana ako se zatraži. Zatim otvori HTTPS adresu u Chrome-u.
- **iPhone/iPad:** preuzmi fajl u Safari-ju i instaliraj profil u „Podešavanja“ → „Preuzet profil“. Zatim idi na „Podešavanja“ → „Opšte“ → „Informacije“ → „Podešavanja poverenja za sertifikate“ i uključi potpuno poverenje za „Magacin Local Network Root CA“. Otvori HTTPS adresu u Safari-ju.

Ako se prikaže upozorenje o sertifikatu, nemoj ga zaobilaziti; proveri da li je CA instaliran i potpuno pouzdan, pa ponovo otvori HTTPS adresu. Ako se promeni IP adresa računara, ponovo pokreni server i koristi novu adresu koju ispiše.

## Rad u aplikaciji

- Dodaj magacine i vrste artikala u „Podešavanja“. Naziv magacina ili vrste možeš izmeniti bez obzira na stanje zaliha. Magacin ili vrstu možeš obrisati samo kada je ukupno stanje nula; magacin se ne može obrisati ako postoje sačuvani nalozi ili promet.
- U „Stanje zaliha“ napravi artikal sa jedinstvenom šifrom, opisom, mernom jedinicom (kom, m, kg, g ili l), minimalnom količinom i lokacijom: red / polica / nivo. Količine za artikle merene u komadima moraju biti celi brojevi, dok količine za m, kg, g i l mogu imati jednu decimalu. Minimalna količina se podešava pri kreiranju ili izmeni artikla, a podrazumevana vrednost je nula. Artikal sa stanjem nula možeš obrisati. Ako ima istoriju prometa, uklanja se iz aktivnog stanja, a istorijski podaci ostaju sačuvani.
- U „Stanje zaliha“ je podrazumevano izabrano „Svi magacini“ i prikazani su svi artikli. Izaberi pojedinačni magacin u gornjem izboru da prikažeš samo njegove artikle. Polje za pretragu traži šifru ili opis unutar trenutno izabranog opsega; rezultati iz svih magacina prikazuju i naziv magacina, poziciju i količinu.
- Administrator može da izmeni šifru, vrstu, opis i lokaciju artikla kroz akciju „Izmeni“. Kada su prikazani svi magacini, može se promeniti i magacin artikla.
- Šifra artikla je ujedno sadržaj njegovog QR koda. U „Stanje zaliha“ možeš odštampati QR nalepnicu uz svaki artikal ili odštampati sve nalepnice za izabrani magacin. U „Podešavanja“ možeš pripremiti etikete samo za artikle koji su trenutno na stanju u svim magacinima. Etikete su 100 × 40 mm, raspoređene po 12 na A4 portrait strani (dve kolone, šest redova); QR kod je levo, a desno su šifra, opis i lokacija. U štampačkom prozoru izaberi čuvanje kao PDF.
- Pri prijemu robe pretraži artikle po šifri ili opisu i izaberi rezultat, umesto da tražiš artikal u padajućoj listi. Količine za prijem, poručivanje i izdavanje moraju biti cele za artikle merene u komadima, a za m, kg, g i l mogu imati jednu decimalu. Podrazumevano su dostupni artikli iz svih magacina; izborom magacina možeš suziti spisak. Prijem se evidentira u magacinu kom izabrani artikal pripada. Kartica „Artikli ispod minimalne količine“ prikazuje artikle ispod podešenog minimuma i predlaže količinu do tog minimuma; količinu možeš izmeniti i kreirati sačuvani nalog za porudžbinu. Nalog dobija broj u formatu GGGGMMDD, prikazan je u istom tabu i klikom na broj možeš ponovo otvoriti njegove stavke. Poručeni artikli se sklanjaju sa liste dok se ne evidentira njihov prijem, a nalog možeš odštampati ili sačuvati kao PDF.
- U tabu „Trebovanje“ korisnik pretražuje delove po šifri ili opisu, ili ih dodaje skeniranjem QR koda. Unosi količine i obavezan broj radnog naloga, pa šalje zahtev magacioneru. Magacioner označava pripremljen zahtev kao spreman, može otkazati pojedinačni artikal ili celo trebovanje pre predaje, a nakon predaje potvrđuje preuzimanje; stanje se umanjuje i izlaz evidentira tek pri potvrdi predaje. Otkazane stavke ostaju vidljive u istoriji, a otkazivanje poslednje aktivne stavke zatvara trebovanje. Zahtevi mogu obuhvatiti artikle iz više magacina, a korisnik može pratiti njihov status.
- Za zaduživanje alata napravi magacine tačnih naziva „Skladište alata“ i „Neispravan alat“. U tabu „Alat“ administrator dodaje alate i početne količine, a kroz akcije „Izmeni“ i „Obriši“ može da menja šifru i naziv ili ukloni alat iz aktivne evidencije. Brisanje nije moguće dok alat ima aktivno zaduženje; istorija zaduženja i promena ostaje sačuvana. Zaduženje traži izbor alata i količina, primaoca, lokaciju, posao i broj naloga. Količina se skida sa raspoloživog stanja. Alat se može vratiti u skladište ili prebaciti u „Neispravan alat“ direktno sa stanja ili iz aktivnog zaduženja. Stanje, zaduženja i promene prikazuju se u tabu „Alat“, nezavisno od običnih artikala.
- „Promet i nalozi“ prikazuje podatke iz svih magacina podrazumevano; izborom magacina možeš suziti prikaz. Predata trebovanja prikazana su u posebnoj tabeli, a otkazana u prometu sa tipom „Otkazano“; obe vrste se uklanjaju iz administratorskog pregleda trebovanja. Klikom na datum i vreme u istoriji otvaraju se detalji prometa, prijema, naloga ili trebovanja. Izvoz prometa prati isti izbor.
- CSV izvoz stanja obuhvata trenutno izabrani magacin ili sve magacine; izvoz svih magacina uključuje kolonu sa nazivom magacina. Količine za merne jedinice „kom“ i „komad“ izvoze se kao celi brojevi. Izvoz prometa prati izbor na strani „Promet i nalozi“ ili „Podešavanja“ i podržava izbor početnog i/ili krajnjeg datuma; izabrani dani su uključeni u rezultat.
- U „Podešavanja“ → „Uvoz artikala iz CSV-a“ izaberi UTF-8 CSV sa zaglavljem `sifra,magacin,vrsta,opis` (podržani su i engleski nazivi kolona `sku,warehouse,category,description`). Zarez i tačka-zarez se prepoznaju automatski; polja u navodnicima mogu sadržati separator. Nepoznati magacini i vrste se kreiraju. Postojeće šifre se preskaču bez izmene artikla, a rezultat prikazuje duplikate i neispravne redove.

## Korisnički nalozi

- Administrator može da kreira dodatne korisnike u „Podešavanja“ → „Korisnici“.
- Korisnik se prijavljuje istom prijavnom formom kao administrator, ali ima pristup stranama „Stanje zaliha“ i „Trebovanje“. Evidenciju alata može da pregleda samo administrator.
- Korisnik vidi stanje iz svih magacina, ne može da bira magacin i ne može da kreira ili menja artikle niti evidentira prijem robe.
- Korisnik može da kreira trebovanje sa obaveznim brojem radnog naloga i prati da li je zahtev na čekanju, spreman, predat ili otkazan. Magacioner u istom tabu pregleda zahteve, potvrđuje pripremu i predaju, ili otkazuje stavke i cela trebovanja pre predaje; zalihe se ažuriraju tek pri predaji.
- Raniji nalozi za preuzimanje ostaju prikazani u „Promet i nalozi“; broj novih naloga tamo se resetuje kada administrator otvori taj prikaz.

## Rezervna kopija

Za kopiju baze zaustavi server i sačuvaj `data\warehouse.sqlite`. Za prenos baze kopiraj ceo folder `data\` kada server nije pokrenut. CSV izvoz je namenjen tabelarnim podacima, ne zameni punu rezervnu kopiju.

## QR dekoder

`jsqr.js` je lokalno uključena JavaScript biblioteka jsQR 1.4.0 pod Apache License 2.0; licenca je priložena u `LICENSE-jsQR.txt`. `qrcode-generator.js` je lokalno uključena biblioteka qrcode-generator 1.4.4 pod MIT licencom; licenca je priložena u `LICENSE-qrcode-generator.txt`. QR generisanje i dekodiranje rade u pregledaču, uključujući skeniranje videa uživo; slike se ne šalju van uređaja.

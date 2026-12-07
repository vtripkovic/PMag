# Magacin

Lokalna web aplikacija za evidenciju više magacina. Radi na Windows računaru uz ugrađeni Windows PowerShell i SQLite; Node, Python i internet veza za rad aplikacije nisu potrebni.

## Pokretanje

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

- Dodaj magacine i vrste artikala u „Podešavanja“.
- U „Stanje zaliha“ napravi artikal sa jedinstvenom šifrom, opisom i lokacijom: red / polica / nivo.
- U „Stanje zaliha“ je podrazumevano izabrano „Svi magacini“ i prikazani su svi artikli. Izaberi pojedinačni magacin u gornjem izboru da prikažeš samo njegove artikle. Polje za pretragu traži šifru ili opis unutar trenutno izabranog opsega; rezultati iz svih magacina prikazuju i naziv magacina, poziciju i količinu.
- Šifra artikla je ujedno sadržaj njegovog QR koda. U „Stanje zaliha“ možeš odštampati QR nalepnicu uz svaki artikal ili odštampati sve nalepnice za izabrani magacin. Nalepnica sadrži QR kod, šifru, opis i lokaciju; štampu možeš sačuvati kao PDF.
- Pri prijemu robe pretraži artikle po šifri ili opisu i izaberi rezultat, umesto da tražiš artikal u padajućoj listi. Podrazumevano su dostupni artikli iz svih magacina; izborom magacina možeš suziti spisak. Prijem se evidentira u magacinu kom izabrani artikal pripada.
- Za izdavanje izaberi „Kamera uživo“ i usmeri kameru na QR kod ili ručno unesi šifru artikla iz bilo kog magacina. Svako dodavanje stavlja jedan komad u nalog; količinu podešavaš u „Sadržaj naloga“. Jedan nalog može sadržati artikle iz više magacina; količina se skida iz magacina u kom se svaki artikal vodi. Izvorni magacin je prikazan uz stavku u nalogu. Unesi i obavezni broj radnog naloga pre potvrde; prikazuje se u istoriji i CSV prometu. Skeniranje se obrađuje lokalno u pregledaču, bez slanja slike preko mreže.
- „Promet i nalozi“ prikazuje podatke iz svih magacina podrazumevano; izborom magacina možeš suziti prikaz. Izvoz prometa prati isti izbor.
- CSV izvoz stanja obuhvata trenutno izabrani magacin. Izvoz prometa prati izbor na strani „Promet i nalozi“ i podržava izbor početnog i/ili krajnjeg datuma; izabrani dani su uključeni u rezultat.

## Rezervna kopija

Za kopiju baze zaustavi server i sačuvaj `data\warehouse.sqlite`. Za prenos baze kopiraj ceo folder `data\` kada server nije pokrenut. CSV izvoz je namenjen tabelarnim podacima, ne zameni punu rezervnu kopiju.

## QR dekoder

`jsqr.js` je lokalno uključena JavaScript biblioteka jsQR 1.4.0 pod Apache License 2.0; licenca je priložena u `LICENSE-jsQR.txt`. `qrcode-generator.js` je lokalno uključena biblioteka qrcode-generator 1.4.4 pod MIT licencom; licenca je priložena u `LICENSE-qrcode-generator.txt`. QR generisanje i dekodiranje rade u pregledaču, uključujući skeniranje videa uživo; slike se ne šalju van uređaja.

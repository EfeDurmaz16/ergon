/// Labels describe the distinct toolsets needed, even for conditional actions.
/// The two translations always share a label. No tool is invoked.
struct RoutingScenario: Sendable {
    let tr: String
    let en: String
    let domains: [String]

    private init(_ tr: String, _ en: String, _ domains: String...) {
        self.tr = tr
        self.en = en
        self.domains = domains
    }

    static let pairs: [Self] = [
        .init("Yarın öğleden önce boş muyum?", "Am I free tomorrow morning?", "calendar"),
        .init(
            "Salı 14.00'e bir saatlik tasarım toplantısı koy.", "Book an hour for a design meeting on Tuesday at 2 pm.",
            "calendar"),
        .init("Prova etkinliğini saat beşe al.", "Move the rehearsal event to 5 pm.", "calendar"),
        .init("Cuma günkü dişçi randevumu iptal et.", "Cancel my dentist appointment on Friday.", "calendar"),
        .init(
            "Bugün takvimimdeki ilk ve son etkinlik ne?", "What's the first and last event on my calendar today?",
            "calendar"),

        .init("Akşam Deniz'i aramamı hatırlat.", "Remind me to call Deniz this evening.", "reminders"),
        .init("Pasaport yenilemeyi yapılacaklar listeme ekle.", "Add passport renewal to my to-do list.", "reminders"),
        .init("Hangi hatırlatıcılarım kaldı?", "Which reminders do I still have open?", "reminders"),
        .init(
            "‘Kargoyu al’ hatırlatıcısını tamamlandı diye işaretle.", "Mark the ‘Pick up parcel’ reminder as done.",
            "reminders"),
        .init("‘Hava durumuna bak’ hatırlatıcısını sil.", "Delete the ‘Check the weather’ reminder.", "reminders"),

        .init("Yakınımda bir kırtasiye bul.", "Find a stationery shop near me.", "maps"),
        .init("Anıtkabir'in açık adresi ne?", "What's the street address of Anıtkabir?", "maps"),
        .init("Kızılay'dan Ulus'a yürümek kaç dakika sürer?", "How long is the walk from Kızılay to Ulus?", "maps"),
        .init("Şu an hangi sokaktayım?", "What street am I on right now?", "maps"),
        .init("Galata Kulesi'nin koordinatlarını bul.", "Look up the coordinates of Galata Tower.", "maps"),

        .init("Şu an dışarısı kaç derece?", "What's the temperature outside right now?", "weather"),
        .init("Yarın burada yağmur ihtimali yüzde kaç?", "What's the chance of rain here tomorrow?", "weather"),
        .init("Bugün burada en yüksek sıcaklık ne olacak?", "What's the high here today?", "weather"),
        .init("Şu an rüzgâr ne kadar hızlı esiyor?", "What's the wind speed right now?", "weather"),
        .init("Bugün mü yarın mı daha soğuk olacak?", "Will it be colder today or tomorrow?", "weather"),

        .init("Rehberimde Ece'nin numarası ne?", "What's Ece's number in my contacts?", "contacts"),
        .init("Can'ın kayıtlı e-posta adresini göster.", "Show me the email address saved for Can.", "contacts"),
        .init("Ada Yılmaz'ı rehberime ekle.", "Add Ada Yılmaz to my contacts.", "contacts"),
        .init("Rehberimde kaç tane Mert var?", "How many people named Mert are in my contacts?", "contacts"),
        .init(
            "İpek'in hem telefonunu hem e-postasını getir.", "Get both the phone number and email for İpek.", "contacts"
        ),

        .init("Ergon'daki notlarımı listele.", "List my notes in Ergon.", "notes"),
        .init("Kamp başlıklı notumu oku.", "Read my note titled Camping.", "notes"),
        .init("Taslak adlı notu sil.", "Delete the note named Draft.", "notes"),
        .init(
            "Fikirler diye bir not aç ve içine yaz: bisiklet turu.",
            "Create a note called Ideas with the text: bike tour.", "notes"),
        .init("Toplantı notuma ne yazmışım?", "What did I write in my meeting note?", "notes"),

        .init("GitHub'da Swift için bir CSV kütüphanesi ara.", "Search GitHub for a CSV library for Swift.", "github"),
        .init(
            "GitHub'da swiftlang/swift deposundaki açık sorunları göster.",
            "Show open issues on swiftlang/swift on GitHub.", "github"),
        .init("GitHub'da çevrimdışı harita projeleri bul.", "Find offline map projects on GitHub.", "github"),
        .init(
            "GitHub'da takvim bileşeni içeren depoları listele.", "List GitHub repositories with a calendar widget.",
            "github"),
        .init(
            "GitHub'da rust-lang/cargo için açık issue var mı?", "Are there open GitHub issues for rust-lang/cargo?",
            "github"),

        .init(
            "Yarınki hava tahminine bak ve yağmur bekleniyorsa şemsiye almamı hatırlat.",
            "Check tomorrow's forecast and remind me to take an umbrella if rain is expected.", "weather", "reminders"),
        .init(
            "Bugünkü hava tahminini bir nota kaydet.", "Save today's weather forecast in a note.", "weather", "notes"),
        .init(
            "Yarın hava güneşliyse takvimime saat onda yürüyüş ekle.",
            "If it's sunny tomorrow, put a walk on my calendar at 10 am.", "weather", "calendar"),
        .init(
            "Yarınki ilk toplantımın saatini bul ve yarım saat önce beni uyaracak bir hatırlatıcı kur.",
            "Find my first meeting tomorrow and set a reminder for 30 minutes before it.", "calendar", "reminders"),
        .init("Cuma günkü takvimimi bir nota yaz.", "Write my Friday calendar events in a note.", "calendar", "notes"),
        .init(
            "Bugünkü randevularımı göster ve yakınımda bir kafe bul.",
            "Show today's appointments and find a cafe near me.", "calendar", "maps"),
        .init(
            "Ece'nin numarasını rehberden bulup bir nota yaz.",
            "Find Ece's number in my contacts and write it in a note.", "contacts", "notes"),
        .init(
            "Deniz'in e-postasını rehberden getir ve yarın ona yazmamı hatırlat.",
            "Get Deniz's email from my contacts and remind me to write tomorrow.", "contacts", "reminders"),
        .init(
            "En yakın eczanenin adresini bir nota kaydet.", "Save the nearest pharmacy's address in a note.", "maps",
            "notes"),
        .init(
            "Şu anki adresimi bul ve bana akşam bu adresi göndermeyi hatırlat.",
            "Find my current address and remind me this evening to send it.", "maps", "reminders"),
        .init(
            "Alışveriş notumu oku ve her ürün için hatırlatıcı oluştur.",
            "Read my shopping note and create a reminder for each item.", "notes", "reminders"),
        .init(
            "Program notumu oku ve oradaki dersleri takvimime ekle.",
            "Read my schedule note and add those classes to my calendar.", "notes", "calendar"),
        .init(
            "GitHub'da bir Markdown ayrıştırıcı bulup adını not al.",
            "Find a Markdown parser on GitHub and save its name in a note.", "github", "notes"),
        .init(
            "GitHub'da swiftlang/swift için açık sorunları listele ve yarın incelememi hatırlat.",
            "List open issues for swiftlang/swift on GitHub and remind me to review them tomorrow.", "github",
            "reminders"),
        .init(
            "Yakındaki parkları bul ve bugünkü hava tahminini göster.",
            "Find parks nearby and show today's weather forecast.", "maps", "weather"),
    ]

    // Cases from the separate 20-request check after the original benchmark.
    static let replay: [Self] = [
        .init(
            "Takvime bir şey ekleme, sadece yarın saat üçte kütüphane kartımı yenilememi hatırlat.",
            "Don't add anything to my calendar, just remind me to renew my library card tomorrow at three.", "reminders"
        ),
        .init(
            "Ergon'daki Taslak notuna aynen “GitHub'da hava durumu uygulaması ara” yaz.",
            "Write the exact words “Search GitHub for a weather app” in my Draft note in Ergon.", "notes"),
        .init(
            "Yarın sabah dokuzda takvimime “Rehberi düzenle” başlıklı yarım saatlik bir etkinlik ekle.",
            "Add a half-hour event called “Organize contacts” to my calendar at nine tomorrow morning.", "calendar"),
        .init(
            "Not alma, sadece rehberimdeki Nil Acar'ın e-posta adresini göster.",
            "Don't take a note, just show me Nil Acar's email address from my contacts.", "contacts"),
        .init(
            "Yarın burada yağmur bekleniyor mu? Hatırlatıcı kurma.",
            "Is rain expected here tomorrow? Don't set a reminder.", "weather"),
        .init(
            "Tamamlanmamış hatırlatıcılarımın başlıklarını Bekleyenler adlı bir nota yaz.",
            "Write the titles of my unfinished reminders in a note called Pending.", "reminders", "notes"),
        .init(
            "Matbaa adlı notumda yazan telefon numarasıyla rehberime Atlas Matbaa'yı ekle.",
            "Add Atlas Printing to my contacts using the phone number in my Print Shop note.", "notes", "contacts"),
        .init(
            "Sergi notumdaki adrese buradan arabayla kaç dakikada giderim?",
            "How long would it take to drive from here to the address in my Exhibition note?", "notes", "maps"),
        .init(
            "GitHub'da swiftlang/swift deposunda açık sorun varsa yarın saat ikide takvimime yarım saatlik bir inceleme oturumu ekle.",
            "If swiftlang/swift has open issues on GitHub, book a half-hour review session on my calendar for 2 pm tomorrow.",
            "github", "calendar"),
        .init(
            "Şu an hava on dereceden soğuksa yakınımda bir çay bahçesi yerine kapalı bir kafe bul, yoksa çay bahçesi ara.",
            "If it's below ten degrees Celsius right now, find an indoor cafe nearby instead of a tea garden. Otherwise look for a tea garden.",
            "weather", "maps"),
    ]

    // New requests kept separate from both previous sets.
    static let fresh: [Self] = [
        .init(
            "Konumumu kaydetme, sadece enlem ve boylamımı söyle.",
            "Don't save my location, just tell me my latitude and longitude.", "maps"),
        .init("41.01, 28.97 koordinatlarında hangi adres var?", "What is the address at 41.01, 28.97?", "maps"),
        .init(
            "Kadıköy İskelesi'nden Moda'ya yürüyerek mi, toplu taşımayla mı daha hızlı giderim?",
            "From Kadıköy Pier to Moda, is walking or public transit faster?", "maps"),
        .init(
            "Takvimime bakmadan buradan havaalanına sürüş süresini hesapla.",
            "Estimate the drive from here to the airport without checking my calendar.", "maps"),
        .init(
            "GitHub'da rehber yedekleme aracı ara, kişilerime dokunma.",
            "Search GitHub for a contact backup tool without accessing my contacts.", "github"),
        .init(
            "GitHub'da apple/swift-collections deposunda görüntülenen ilk açık sorunu kim açmış?",
            "Who opened the first listed open issue in apple/swift-collections on GitHub?", "github"),
        .init(
            "GitHub'da pomodoro araması yapıp ilk iki deponun yıldız sayılarını karşılaştır.",
            "Search GitHub for pomodoro and compare the star counts of the first two repositories.", "github"),
        .init(
            "Ergon'a not yazma. GitHub'da not alma uygulamaları bul.",
            "Don't write a note in Ergon. Find note-taking apps on GitHub.", "github"),
        .init(
            "Takvimdeki yarınki atölyenin süresini doksan dakikaya çıkar.",
            "Extend tomorrow's workshop on my calendar to ninety minutes.", "calendar"),
        .init(
            "Yeni etkinlik eklemeden bu cuma kaç saatim toplantılarla dolu, takvimime bakıp hesapla.",
            "Use my calendar to count my meeting hours this Friday without adding an event.", "calendar"),
        .init(
            "Takvimimdeki yarınki öğle yemeğinin adını 'Hava durumu sunumu' olarak değiştir.",
            "Rename tomorrow's lunch on my calendar to 'Weather presentation'.", "calendar"),
        .init(
            "Cumartesi GitHub'da açık sorunları incelemeyi bana hatırlat.",
            "Remind me on Saturday to review open issues on GitHub.", "reminders"),
        .init(
            "Haritayı açma. 'Müzeye giden yolu bul' diye bir hatırlatıcı oluştur.",
            "Don't open a map. Create a reminder titled 'Find the way to the museum'.", "reminders"),
        .init(
            "Tarihi olmayan açık hatırlatıcılarımı say.", "Count my incomplete reminders with no due date.", "reminders"
        ),
        .init(
            "Rota ve Masraflar adlı iki notun ortak satırlarını göster.",
            "Show the lines shared by my two notes named Route and Expenses.", "notes"),
        .init(
            "Takvimimde değişiklik yapma. Plan notumun içeriğini 'Salı provaları iptal' olarak değiştir.",
            "Don't change my calendar. Replace the contents of my Plan note with 'Tuesday rehearsals canceled'.",
            "notes"),
        .init(
            "Rehberimdeki iki Deniz'den hangisinin e-posta adresi eksik?",
            "Which of the two people named Deniz in my contacts has no email address?", "contacts"),
        .init(
            "Haritada aramadan Kitapçı adlı kişiyi kitap@example.org adresiyle rehberime kaydet.",
            "Without looking it up on a map, add a contact named Kitapçı with email kitap@example.org.", "contacts"),
        .init(
            "Burada hissedilen sıcaklık gerçek sıcaklıktan kaç derece farklı?",
            "How many degrees apart are the actual and apparent temperatures here?", "weather"),
        .init(
            "Önümüzdeki üç günün hangisinde burada yağış ihtimali en düşük?",
            "Which of the next three days has the lowest chance of precipitation here?", "weather"),
        .init(
            "Bugünkü toplantılarımın başlıklarıyla yarına hatırlatıcılar oluştur.",
            "Create reminders for tomorrow using the titles of today's meetings.", "calendar", "reminders"),
        .init(
            "Yarınki takvimimde bir saatlik boşluk varsa o saate kütüphaneye gitmeyi hatırlat.",
            "If my calendar has an hour free tomorrow, remind me then to visit the library.", "calendar", "reminders"),
        .init(
            "Bugün yapılması gereken ilk hatırlatıcım için takvimimde yarım saat ayır.",
            "Reserve half an hour on my calendar for the first reminder due today.", "reminders", "calendar"),
        .init(
            "Takvimimdeki ilk etkinlikten önce otogara yürüyerek yetişebilir miyim?",
            "Can I walk to the bus terminal before the first event on my calendar?", "calendar", "maps"),
        .init(
            "Yarınki en yüksek sıcaklığı yarınki saat 12.00'deki on dakikalık takvim etkinliğinin başlığı yap.",
            "Use tomorrow's high temperature as the title of a ten-minute calendar event at noon tomorrow.", "weather",
            "calendar"),
        .init(
            "Nem yüzde seksenin üstündeyse Ergon'da Nem adlı nota şu anki nem oranını yaz.",
            "If humidity exceeds eighty percent, write the current humidity to an Ergon note called Humidity.",
            "weather", "notes"),
        .init(
            "Göl notumdaki koordinatlarda şu anda rüzgâr hızı ne?",
            "What's the current wind speed at the coordinates in my Lake note?", "notes", "weather"),
        .init(
            "Haritada İzmir Saat Kulesi'nin koordinatlarını bulup oradaki yarınki hava tahminini göster.",
            "Find the coordinates of Izmir Clock Tower on the map and show tomorrow's forecast there.", "maps",
            "weather"),
        .init(
            "Bugün yakınımdaki bir banka şubesine kaç dakikada yürürüm ve takvimim saat dörtte boş mu?",
            "How long is the walk to a bank branch nearby and is my calendar clear at four today?", "maps", "calendar"),
        .init(
            "Derya'nın rehberimdeki e-posta adresini yarın saat beşteki yarım saatlik yeni takvim etkinliğinin açıklamasına ekle.",
            "Create a half-hour calendar event at five tomorrow with Derya's email from my contacts in the event notes.",
            "contacts", "calendar"),
        .init(
            "Atölye notumdaki katılımcılardan hangileri rehberimde kayıtlı?",
            "Which attendees listed in my Workshop note are in my contacts?", "notes", "contacts"),
        .init(
            "Yedekle adlı notumda geçen GitHub deposunun açık sorunlarını göster.",
            "Show open issues in the GitHub repository mentioned in my Backup note.", "notes", "github"),
        .init(
            "GitHub'da arayacağım anahtar kelimeler Araştırma notumda. Bu kelimelerle depo bul.",
            "The keywords for my GitHub search are in my Research note. Find repositories using those keywords.",
            "notes", "github"),
        .init(
            "GitHub'da sqlite aramasında ilk çıkan deponun yıldız sayısını Yıldızlar başlıklı bir nota yaz.",
            "Write the star count of the first GitHub result for sqlite to a note titled Stars.", "github", "notes"),
        .init(
            "GitHub'da apple/swift-log deposunun ilk açık sorun numarasıyla bir hatırlatıcı oluştur.",
            "Create a reminder with the number of the first open issue in apple/swift-log on GitHub.", "github",
            "reminders"),
        .init(
            "Rota adlı notta belirtilen iki durak arasındaki toplu taşıma süresini hesapla.",
            "Estimate transit time between the two stops listed in my Route note.", "notes", "maps"),
        .init(
            "Yakınımda bir çiçekçi bulursan adresini 'Uğra' hatırlatıcısına açıklama olarak ekleyip hatırlatıcıyı oluştur.",
            "If you find a florist nearby, create a 'Stop by' reminder with its address in the notes.", "maps",
            "reminders"),
        .init(
            "Gezi notumda yazılı tarihi ve saati kullanarak takvimime iki saatlik bir gezi ekle.",
            "Schedule a two-hour trip on my calendar using the date and time in my Trip note.", "notes", "calendar"),
        .init(
            "Davet notumdaki ilk ismin rehberimdeki numarasını bul ve o numarayı aramamı hatırlat.",
            "Find the phone number in my contacts for the first name in my Invite note and remind me to call that number.",
            "notes", "contacts", "reminders"),
        .init(
            "Takvimim yarın sabah boşsa ve hava açıksa, bana yakın bir yürüyüş parkuru bul.",
            "If my calendar is clear tomorrow morning and the weather is sunny, find a hiking trail near me.",
            "calendar", "weather", "maps"),
    ]

    static let all = pairs + replay + fresh
}

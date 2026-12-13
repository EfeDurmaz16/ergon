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
}

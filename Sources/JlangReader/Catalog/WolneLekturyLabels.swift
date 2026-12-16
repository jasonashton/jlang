import Foundation

/// Bilingual Polish–English display labels for Wolne Lektury genres, epochs, literary forms, and difficulty.
public enum WolneLekturyLabels {
    public static func metadata(_ label: String) -> String {
        let polish = label.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        let english = polish.compactMap { englishLabels[$0] }
        guard !english.isEmpty, polish.count == english.count else { return label }
        return "\(label) (\(english.joined(separator: ", ")))"
    }

    public static func difficulty(_ level: WolneLekturyDifficulty) -> String {
        let polish: String
        switch level {
        case .easier: polish = "Łatwiejsze"
        case .moderate: polish = "Średnie"
        case .challenging: polish = "Trudniejsze"
        case .unrated: polish = "Bez oceny"
        }
        return "\(polish) (\(level.rawValue))"
    }

    private static let englishLabels = [
        "Aforyzm": "Aphorism",
        "Akt prawny": "Legal act",
        "Artykuł": "Article",
        "Artykuł naukowy": "Scholarly article",
        "Bajka": "Fable",
        "Bajka ludowa": "Folktale",
        "Ballada": "Ballad",
        "Barok": "Baroque",
        "Baśń": "Fairy tale",
        "Biografia": "Biography",
        "chanson de geste": "Heroic epic",
        "Dialog": "Dialogue",
        "Dramat": "Drama",
        "dramat": "Drama",
        "Dramat antyczny": "Classical drama",
        "Dramat historyczny": "Historical drama",
        "Dramat niesceniczny": "Closet drama",
        "Dramat poetycki": "Poetic drama",
        "Dramat romantyczny": "Romantic drama",
        "Dramat szekspirowski": "Shakespearean drama",
        "Dramat wierszowany": "Verse drama",
        "Dramat współczesny": "Contemporary drama",
        "Dwudziestolecie międzywojenne": "Interwar period",
        "Dziennik": "Diary",
        "Epigramat": "Epigram",
        "Epika": "Narrative literature",
        "Epos": "Epic",
        "Erotyk": "Love poem",
        "Esej": "Essay",
        "Farsa": "Farce",
        "Felieton": "Column",
        "Fraszka": "Light verse",
        "Gawęda": "Informal tale",
        "Gawęda szlachecka": "Tale of the gentry",
        "Humoreska": "Humorous sketch",
        "Hymn": "Hymn",
        "Jasełka": "Nativity play",
        "Kazanie": "Sermon",
        "Komedia": "Comedy",
        "Komediodramat": "Comedy-drama",
        "Kronika": "Chronicle",
        "Legenda": "Legend",
        "Liryka": "Lyric poetry",
        "List": "Letter",
        "Manifest": "Manifesto",
        "Melodramat": "Melodrama",
        "Młoda Polska - modernizm": "Young Poland (Modernism)",
        "Modernizm": "Modernism",
        "Nowela": "Novella",
        "Oda": "Ode",
        "Odczyt": "Lecture",
        "Odezwa": "Proclamation",
        "Opowiadanie": "Short story",
        "opowiadanie naukowe": "Science story",
        "Oświecenie": "Enlightenment",
        "Pamiętnik": "Memoir",
        "Pieśń": "Song",
        "Plankt": "Lament",
        "Poemat": "Long poem",
        "Poemat alegoryczny": "Allegorical poem",
        "poemat dydaktyczny": "Didactic poem",
        "Poemat dygresyjny": "Digressive poem",
        "Poemat heroikomiczny": "Mock epic",
        "Poemat prozą": "Prose poem",
        "Pogadanka": "Informal talk",
        "Poradnik": "Guide",
        "Powiastka filozoficzna": "Philosophical tale",
        "Powieść": "Novel",
        "powieść dla dzieci i młodzieży": "Children’s and young adult novel",
        "powieść dworna": "Courtly romance",
        "Powieść epistolarna": "Epistolary novel",
        "powieść fantastyczna": "Fantasy novel",
        "powieść grozy": "Horror novel",
        "powieść historyczna": "Historical novel",
        "powieść kryminalna": "Crime novel",
        "powieść obyczajowa": "Social novel",
        "Powieść poetycka": "Verse novel",
        "powieść pozytywistyczna": "Positivist novel",
        "powieść przygodowa": "Adventure novel",
        "powieść psychologiczna": "Psychological novel",
        "Pozytywizm": "Positivism",
        "Praca naukowa": "Scholarly work",
        "Proza poetycka": "Poetic prose",
        "Przypowieść": "Parable",
        "Psalm": "Psalm",
        "Publicystyka": "Journalism",
        "Renesans": "Renaissance",
        "Reportaż": "Reportage",
        "Reportaż podróżniczy": "Travel reportage",
        "Romantyzm": "Romanticism",
        "Rozprawa": "Dissertation",
        "Rozprawa polityczna": "Political essay",
        "Różne": "Miscellaneous",
        "Satyra": "Satire",
        "Sielanka": "Pastoral",
        "Sonet": "Sonnet",
        "Starożytność": "Antiquity",
        "Średniowiecze": "Middle Ages",
        "Tekst religijny": "Religious text",
        "Tragedia": "Tragedy",
        "Tragifarsa": "Tragic farce",
        "Traktat": "Treatise",
        "Tren": "Elegy",
        "Wiersz": "Poem",
        "Wiersz sylabotoniczny": "Syllabic-stress verse",
        "wodewil": "Vaudeville",
        "Współczesność": "Contemporary literature"
    ]
}

defmodule LanguageAppWeb.MarketingController do
  @moduledoc """
  Public, server-rendered marketing landing page (`/` for first-time and
  cookieless visitors, and `/marketing` directly).

  The page is intentionally a single scrollable HTML document so search
  engines, agents, and link previews can index the product, features,
  screenshots, downloads, and FAQ without executing JavaScript.
  """
  use LanguageAppWeb, :controller

  @page_title "Learn Mandarin Chinese, Russian, Spanish & French with graded stories"
  @page_description "BornFluent is a free graded reader for Mandarin Chinese (HSK 1–9), Russian, Spanish, and French (CEFR A1–C2): 200+ leveled stories with synchronized audio, tap-to-look-up words, spaced-repetition flashcards, listening and number games, speaking practice, and a web portal. Native Android and iOS apps with offline downloads, background audio, and car mode are coming soon."
  @api_repo_url "https://github.com/nathanmalishev/BornFluent"
  @app_repo_url "https://github.com/nathanmalishev/BornFluentApp"
  @license_url "https://github.com/nathanmalishev/BornFluent/blob/main/LICENSE"

  @languages [
    %{
      code: "zh",
      native: "中文",
      name: "Mandarin Chinese",
      short_name: "Mandarin",
      levels: "HSK 1–9",
      dot_class: "bg-primary"
    },
    %{
      code: "ru",
      native: "Русский",
      name: "Russian",
      short_name: "Russian",
      levels: "CEFR A1–C2",
      dot_class: "bg-secondary"
    },
    %{
      code: "es",
      native: "Español",
      name: "Spanish",
      short_name: "Spanish",
      levels: "CEFR A1–C2",
      dot_class: "bg-accent"
    },
    %{
      code: "fr",
      native: "Français",
      name: "French",
      short_name: "French",
      levels: "CEFR A1–C2",
      dot_class: "bg-info"
    }
  ]

  @features [
    %{
      icon: "hero-book-open",
      tag: "Graded reader",
      title: "Stories that meet you at your level",
      body:
        "Read HSK 1–9 Mandarin Chinese and CEFR A1–C2 Russian, Spanish, and French graded stories. Vocabulary and grammar are calibrated so every page is challenging without feeling like homework."
    },
    %{
      icon: "hero-speaker-wave",
      tag: "Synced audio",
      title: "Listen while you read",
      body:
        "Chapter narration plays in sync with sentence highlighting. Keep listening in the background or switch to hands-free Car Mode for commutes and road trips."
    },
    %{
      icon: "hero-language",
      tag: "Instant lookup",
      title: "Tap any word to understand it",
      body:
        "Tap a word while reading to see its definition, pinyin or stress marks, and example usage. Save it to your vocabulary in one tap and keep reading."
    },
    %{
      icon: "hero-rectangle-stack",
      tag: "Spaced repetition",
      title: "Review what you actually need",
      body:
        "Smart SRS flashcards bring words back at the right moment. Add a tone guesser for Mandarin plus sentence listening, number listening, and Spot Your Number games for Chinese and Spanish."
    },
    %{
      icon: "hero-microphone",
      tag: "Speaking practice",
      title: "Speak and get real feedback",
      body:
        "Record words and sentences to get a pronunciation score with per-syllable feedback, so you can fix tones, stress, and rhythm before they become habits."
    },
    %{
      icon: "hero-cloud-arrow-down",
      tag: "Offline-first",
      title: "Your library works without signal",
      body:
        "In the upcoming Android app, download stories, chapters, and vocabulary audio — including all 11,008 HSK word clips plus Russian and Spanish word clips. Read, listen, and review flashcards on flights, subways, or anywhere the connection drops."
    },
    %{
      icon: "hero-users",
      tag: "Community",
      title: "Learn from stories made for you",
      body:
        "Generate custom stories from your own word list, or browse the community gallery to read, listen to, and upvote stories from other learners."
    },
    %{
      icon: "hero-device-phone-mobile",
      tag: "Everywhere",
      title: "One calm app across web and mobile",
      body:
        "Use the web portal in any browser today — native Android and iOS apps are coming soon. Your account can sync progress across devices."
    }
  ]

  @screenshots [
    %{
      src: "/images/marketing/library.webp",
      alt: "BornFluent library screen showing a continue-reading card and HSK story categories",
      title: "Library",
      caption:
        "Pick up where you left off, browse HSK and CEFR-leveled stories, and discover community picks."
    },
    %{
      src: "/images/marketing/reader.webp",
      alt:
        "BornFluent reader screen with pinyin, translations, synchronized audio, and tap-to-lookup words",
      title: "Reader",
      caption:
        "Read with pinyin, inline translations, and synced audio that follows every sentence."
    },
    %{
      src: "/images/marketing/vocabulary.webp",
      alt: "BornFluent vocabulary review hub showing due cards and review modes",
      title: "Vocabulary",
      caption: "Every saved word in one place, with due counts and a quick path into review."
    },
    %{
      src: "/images/marketing/flashcards.webp",
      alt: "BornFluent spaced-repetition flashcard for the Mandarin word for today",
      title: "Flashcards",
      caption: "Rate cards honestly and let spaced repetition schedule the next review for you."
    },
    %{
      src: "/images/marketing/tone-guess.webp",
      alt: "BornFluent tone guesser setup screen with easy, medium, hard, and expert tone pools",
      title: "Tone guesser",
      caption: "Hear a word and identify its tones, with curated pools from HSK 1 through HSK 9."
    },
    %{
      src: "/images/marketing/listening-game.webp",
      alt: "BornFluent listening game level picker for HSK 1 to HSK 9 sentences",
      title: "Listening game",
      caption:
        "Hear a sentence and choose what you understood — by HSK or CEFR level, or numbers only."
    },
    %{
      src: "/images/marketing/number-listening.webp",
      alt: "BornFluent number listening screen asking the learner to type the number they hear",
      title: "Number listening",
      caption:
        "Catch numbers by ear and type what you heard, from everyday prices to fast speech."
    },
    %{
      src: "/images/marketing/spot-your-number.webp",
      alt: "BornFluent Spot Your Number game showing a number to watch for while listening",
      title: "Spot Your Number",
      caption: "Wait for your number in a stream of speech and tap the moment you hear it."
    }
  ]

  @faqs [
    %{
      q: "Is BornFluent free?",
      a:
        "Yes. Reading, graded stories, synchronized audio, vocabulary review, games, and the planned offline downloads in the native apps will be free, with no ads or third-party trackers."
    },
    %{
      q: "Which languages can I learn?",
      a:
        "BornFluent currently supports Mandarin Chinese (HSK 1–9) and Russian, Spanish, and French (CEFR A1–C2), with leveled stories, audio, vocabulary review, and listening/number games."
    },
    %{
      q: "Does BornFluent work offline?",
      a:
        "Not yet. Offline downloads are planned for the upcoming native Android app, where you will be able to keep stories and vocabulary audio on your device and read, listen, and review flashcards without an internet connection. The web portal and iOS app do not currently offer offline downloads; the iOS app is coming soon."
    },
    %{
      q: "Are there iOS and Android apps?",
      a:
        "The native iOS and Android apps are coming soon. In the meantime, BornFluent works in mobile browsers on iPhone, iPad, and Android."
    },
    %{
      q: "Do I need an account to start?",
      a:
        "No. You can browse, read, listen, and review vocabulary locally as a guest. Creating a free account lets you sync progress across devices, save your settings, and join community features."
    },
    %{
      q: "What is a graded reader?",
      a:
        "A graded reader is a book or story written to match a learner's vocabulary and grammar level. In BornFluent, each story is labeled by HSK level or CEFR band so you can read real stories without looking up every word."
    }
  ]

  def show(conn, _params) do
    conn
    |> assign(:page_title, @page_title)
    |> assign(:page_description, @page_description)
    |> assign(:canonical_url, url(~p"/"))
    |> assign(:og_type, "website")
    |> assign(:json_ld, json_ld())
    |> assign(:languages, @languages)
    |> assign(:features, @features)
    |> assign(:screenshots, @screenshots)
    |> assign(:faqs, @faqs)
    |> assign(:api_repo_url, @api_repo_url)
    |> assign(:app_repo_url, @app_repo_url)
    |> assign(:license_url, @license_url)
    |> assign(:current_year, Date.utc_today().year)
    |> render(:index)
  end

  defp json_ld do
    %{
      "@context" => "https://schema.org",
      "@graph" => [
        %{
          "@type" => "WebSite",
          "@id" => url(~p"/") <> "#website",
          "name" => "BornFluent",
          "alternateName" => "BornFluent Chinese, Russian, Spanish & French Graded Reader",
          "url" => url(~p"/"),
          "description" => @page_description,
          "inLanguage" => ["en", "zh", "ru", "es", "fr"]
        },
        %{
          "@type" => "Organization",
          "@id" => url(~p"/") <> "#organization",
          "name" => "BornFluent",
          "url" => url(~p"/"),
          "email" => "support@bornfluent.app",
          "sameAs" => [@api_repo_url, @app_repo_url]
        },
        %{
          "@type" => "SoftwareApplication",
          "name" => "BornFluent",
          "url" => url(~p"/"),
          "description" => @page_description,
          "applicationCategory" => "EducationalApplication",
          "operatingSystem" => "Web, Android (coming soon), iOS (coming soon)",
          "offers" => %{"@type" => "Offer", "price" => "0", "priceCurrency" => "USD"},
          "featureList" => Enum.map(@features, & &1.title),
          "sameAs" => [@api_repo_url, @app_repo_url],
          "license" => @license_url,
          "isAccessibleForFree" => true
        },
        %{
          "@type" => "FAQPage",
          "@id" => url(~p"/") <> "#faq",
          "mainEntity" => Enum.map(@faqs, &faq_question/1)
        }
      ]
    }
  end

  defp faq_question(%{q: question, a: answer}) do
    %{
      "@type" => "Question",
      "name" => question,
      "acceptedAnswer" => %{"@type" => "Answer", "text" => answer}
    }
  end
end

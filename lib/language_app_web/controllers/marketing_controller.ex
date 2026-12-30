defmodule LanguageAppWeb.MarketingController do
  @moduledoc """
  Public, server-rendered marketing landing page (`/` for first-time and
  cookieless visitors, and `/marketing` directly).

  The page is intentionally a single scrollable HTML document so search
  engines, agents, and link previews can index the product, features,
  screenshots, downloads, and FAQ without executing JavaScript.
  """
  use LanguageAppWeb, :controller

  @page_title "Learn Mandarin Chinese & Russian with graded stories"
  @page_description "BornFluent is a free graded reader for Mandarin Chinese (HSK 1–9) and Russian (CEFR A1–C2): 123+ leveled stories with synchronized audio, tap-to-look-up words, spaced-repetition flashcards, tone and listening games, speaking practice, and a web portal. Native Android and F-Droid apps add offline downloads, background audio, and car mode. The iOS app is coming soon."

  @app_store_url "https://play.google.com/store/apps/details?id=dev.bornfluent.app"
  @fdroid_url "https://f-droid.org/packages/dev.bornfluent.app/"
  @api_repo_url "https://github.com/nathanmalishev/BornFluent"
  @app_repo_url "https://github.com/nathanmalishev/BornFluentApp"
  @license_url "https://github.com/nathanmalishev/BornFluent/blob/main/LICENSE"

  @features [
    %{
      icon: "hero-book-open",
      tag: "Graded reader",
      title: "Stories that meet you at your level",
      body:
        "Read HSK 1–9 Mandarin Chinese and CEFR A1–C2 Russian graded stories. Vocabulary and grammar are calibrated so every page is challenging without feeling like homework."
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
        "Smart SRS flashcards bring words back at the right moment. Add a tone guesser, sentence listening game, number listening, and Spot Your Number to sharpen your ear."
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
        "In the Android and F-Droid apps, download stories, chapters, and all 11,008 HSK word clips. Read, listen, and review flashcards on flights, subways, or anywhere the connection drops."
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
        "Use the web portal in any browser, or install the native Android, F-Droid, and (coming soon) iOS apps. Your account can sync progress across devices."
    }
  ]

  @screenshots [
    %{
      src: "/images/marketing/library.webp",
      alt: "BornFluent library screen showing a continue-reading card and HSK story categories",
      title: "Library",
      caption:
        "Pick up where you left off, browse HSK-leveled stories, and discover community picks."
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
      caption: "Hear a sentence and choose what you understood — by HSK level or numbers only."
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
        "Yes. Reading, graded stories, synchronized audio, vocabulary review, games, and offline downloads in the native apps are free, with no ads or third-party trackers."
    },
    %{
      q: "Which languages can I learn?",
      a:
        "BornFluent currently supports Mandarin Chinese (HSK 1–9) and Russian (CEFR A1–C2), with leveled stories, audio, vocabulary review, and practice games for both."
    },
    %{
      q: "Does BornFluent work offline?",
      a:
        "Yes, in the native Android and F-Droid apps. Download official stories and vocabulary audio to your device and keep reading, listening, and reviewing flashcards without an internet connection. The web portal and iOS app do not currently offer offline downloads; the iOS app is coming soon."
    },
    %{
      q: "Is there an iOS app?",
      a:
        "The native iOS app is coming soon. In the meantime, BornFluent works in mobile browsers on iPhone and iPad, and native apps are available for Android and F-Droid."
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
    |> assign(:features, @features)
    |> assign(:screenshots, @screenshots)
    |> assign(:faqs, @faqs)
    |> assign(:app_store_url, @app_store_url)
    |> assign(:fdroid_url, @fdroid_url)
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
          "alternateName" => "BornFluent Mandarin & Russian Graded Reader",
          "url" => url(~p"/"),
          "description" => @page_description,
          "inLanguage" => ["en", "zh", "ru"]
        },
        %{
          "@type" => "Organization",
          "@id" => url(~p"/") <> "#organization",
          "name" => "BornFluent",
          "url" => url(~p"/"),
          "email" => "support@bornfluent.app",
          "sameAs" => [@api_repo_url, @app_repo_url, @fdroid_url]
        },
        %{
          "@type" => "SoftwareApplication",
          "name" => "BornFluent",
          "url" => url(~p"/"),
          "description" => @page_description,
          "applicationCategory" => "EducationalApplication",
          "operatingSystem" => "Android, Web, iOS (coming soon)",
          "offers" => %{"@type" => "Offer", "price" => "0", "priceCurrency" => "USD"},
          "featureList" => Enum.map(@features, & &1.title),
          "downloadUrl" => @app_store_url,
          "installUrl" => @fdroid_url,
          "sameAs" => [@api_repo_url, @app_repo_url, @fdroid_url],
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

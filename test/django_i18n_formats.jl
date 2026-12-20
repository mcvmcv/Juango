# Django's i18n formatting tests, ported (#227): tests/i18n FormattingTests (get_format, sanitize_separators,
# localize_input, {% localize %} and |unlocalize, the locale's separators in number formatting).
# julia --project=test test/django_i18n_formats.jl   (see setup.jl)
#
# Django 5 localizes template output by default; Juango only inside {% localize on %} or with |localize
# (#271). Juango has formats for fewer locales than Django; the others use the settings. Each test keeps
# its Django name in a comment.
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

@testset "django i18n: FormattingTests" begin
    t(s, d = Dict{String,Any}()) = render(Template(s), Dict{String,Any}(d))
    n, f, dt, d = 66666, 99999.999, DateTime(2009, 12, 31, 20, 50), Date(2009, 12, 31)
    @test Juango.get_format("DEBUG") == "DEBUG"                                           # test_format_arbitrary_settings
    @test Juango.get_format("SECRET_KEY") == "SECRET_KEY"
    with_language("de") do                                                                # test_get_format (the locale's)
        @test Juango.get_format("DECIMAL_SEPARATOR") == "," && Juango.get_format("THOUSAND_SEPARATOR") == "."
        @test Juango.get_format("DATE_FORMAT") == "j. F Y" && Juango.get_format("SHORT_DATE_FORMAT") == "d.m.Y"
        @test Juango.get_format("FIRST_DAY_OF_WEEK") == 1 && Juango.get_format("NUMBER_GROUPING") == 3
        @test "%d.%m.%Y" in Juango.get_format("DATE_INPUT_FORMATS")
    end
    @test Juango.get_format("DECIMAL_SEPARATOR", "fr") == "," && Juango.get_format("THOUSAND_SEPARATOR", "fr") == "\u00a0"
    override_settings(DECIMAL_SEPARATOR = "!", THOUSAND_SEPARATOR = "#", NUMBER_GROUPING = 2, FIRST_DAY_OF_WEEK = 5) do   # (a language without formats: the settings)
        with_language("sw") do
            @test Juango.get_format("DECIMAL_SEPARATOR") == "!" && Juango.get_format("THOUSAND_SEPARATOR") == "#"
            @test Juango.get_format("NUMBER_GROUPING") == 2 && Juango.get_format("FIRST_DAY_OF_WEEK") == 5
            @test Juango.get_format("DATE_FORMAT") == "N j, Y"
        end
    end
    @test Juango.get_format("de").decimal == ","                                          # (Juango's: a language's formats at once)
    # #422: each language's TIME_FORMAT, SHORT_DATETIME_FORMAT, MONTH_DAY_FORMAT and YEAR_MONTH_FORMAT (test_l10n_enabled)
    cg_t = Dates.Time(10, 15)
    with_language("en") do
        @test Juango.get_format("SHORT_DATETIME_FORMAT") == "m/d/Y P" && Juango.get_format("TIME_FORMAT") == "P"
        @test t("{{ d|date:\"YEAR_MONTH_FORMAT\" }}", Dict("d" => d)) == "December 2009"
        @test t("{{ dt|date:\"SHORT_DATETIME_FORMAT\" }}", Dict("dt" => dt)) == "12/31/2009 8:50 p.m."
        @test t("{{ t|time }}", Dict("t" => cg_t)) == "10:15 a.m." && t("{{ t|time:\"TIME_FORMAT\" }}", Dict("t" => cg_t)) == "10:15 a.m."
    end
    with_language("de") do
        @test Juango.get_format("SHORT_DATETIME_FORMAT") == "d.m.Y H:i" && Juango.get_format("TIME_FORMAT") == "H:i"
        @test Juango.get_format("MONTH_DAY_FORMAT") == "j. F" && Juango.get_format("YEAR_MONTH_FORMAT") == "F Y"
        @test t("{{ dt|date:\"SHORT_DATETIME_FORMAT\" }}", Dict("dt" => dt)) == "31.12.2009 20:50"
        @test t("{{ t|time:\"TIME_FORMAT\" }}", Dict("t" => cg_t)) == "10:15" && t("{{ t|time }}", Dict("t" => cg_t)) == "10:15"
        @test t("{{ d|date:\"MONTH_DAY_FORMAT\" }}", Dict("d" => d)) == "31. Dezember"
    end
    with_language("es") do
        @test Juango.get_format("YEAR_MONTH_FORMAT") == "F \\d\\e Y" && endswith(t("{{ d|date:\"YEAR_MONTH_FORMAT\" }}", Dict("d" => d)), " de 2009")
        @test t("{{ dt|date:\"SHORT_DATETIME_FORMAT\" }}", Dict("dt" => dt)) == "31/12/2009 20:50"
    end
    @test Juango.get_format("TIME_FORMAT", "ru") == "G:i" && Juango.get_format("SHORT_DATETIME_FORMAT", "nl") == "j-n-Y H:i"
    override_settings(SHORT_DATETIME_FORMAT = "Y m d") do                                 # (a language without formats: the setting)
        @test Juango.get_format("SHORT_DATETIME_FORMAT", "sw") == "Y m d" && Juango.get_format("TIME_FORMAT", "sw") == "P"
    end

    @test Juango.sanitize_separators(123) == 123                                         # test_sanitize_separators
    with_language("ru") do
        override_settings(USE_THOUSAND_SEPARATOR = true) do
            @test Juango.sanitize_separators("1 234 567") == "1234567"
            @test Juango.sanitize_separators("77 777,777") == "77777.777"
            @test Juango.sanitize_separators("12 345") == "12345"                         # (a plain space for the non-breaking one)
            @test Juango.sanitize_separators("77 777,777") == "77777.777"
        end
    end
    with_language("de") do
        override_settings(USE_THOUSAND_SEPARATOR = true) do
            @test Juango.sanitize_separators("10.234") == "10234"
            @test Juango.sanitize_separators("10.10") == "10.10"                          # (#22171: a dot meant as a decimal point)
            @test Juango.sanitize_separators("1.001,10") == "1001.10"
        end
        @test Juango.sanitize_separators("1001,10") == "1001.10"                          # (no USE_THOUSAND_SEPARATOR: dots stay)
    end
    override_settings(DECIMAL_SEPARATOR = ",", THOUSAND_SEPARATOR = ".", USE_THOUSAND_SEPARATOR = true) do
        with_language("sw") do
            @test Juango.sanitize_separators("1.001,10") == "1001.10" && Juango.sanitize_separators("1001,10") == "1001.10"
            @test Juango.sanitize_separators("1001.10") == "1001.10"
            @test Juango.sanitize_separators("1,001.10") == "1.001.10"                    # (invalid output, as Django's)
        end
    end

    with_language("de") do                                                                # test_localize_input
        @test Juango.localize_input(99999.999) == "99999,999" && Juango.localize_input(n) == "66666"
        @test Juango.localize_input("A string") == "A string" && Juango.localize_input(true) == "True"
        @test Juango.localize_input(d) == "31.12.2009"
        @test Juango.localize_input(dt) == "31.12.2009 20:50:00"
        @test Juango.localize_input(dt, "%Y-%m-%d") == "2009-12-31"                      # (a default format)
        override_settings(USE_THOUSAND_SEPARATOR = true) do
            @test Juango.localize_input(1234567.5) == "1.234.567,5"
        end
    end

    with_language("de") do                                                                # test_localize_templatetag_and_filter
        ctx = Dict{String,Any}("n" => n, "f" => f, "dt" => dt, "d" => d)
        @test t("{% load l10n %}{{ f }}", ctx) == "99999,999"                             # (localized by default, as Django 5's: #271)
        @test t("{% load l10n %}{% localize off %}{{ f }}{% endlocalize %} {{ f|unlocalize }}", ctx) == "99999.999 99999.999"
        @test t("{% load l10n %}{{ f|localize }}", ctx) == "99999,999"
        @test t("{% load l10n %}{% localize on %}{{ f }}{% endlocalize %}", ctx) == "99999,999"
        @test t("{% load l10n %}{% localize %}{{ f }} {{ d }}{% endlocalize %}", ctx) == "99999,999 31. Dezember 2009"
        @test t("{% load l10n %}{% localize on %}{{ f|unlocalize }}{% endlocalize %}", ctx) == "99999.999"
        @test t("{% load l10n %}{% localize off %}{{ f }}{% endlocalize %}", ctx) == "99999.999"
        @test t("{% load l10n %}{% localize on %}{% localize off %}{{ f }}{% endlocalize %}{{ f }}{% endlocalize %}", ctx) == "99999.99999999,999"
        @test t("{% load l10n %}{{ n|unlocalize }}", ctx) == "66666"
        override_settings(USE_THOUSAND_SEPARATOR = true) do
            @test t("{% load l10n %}{% localize on %}{{ n }}{% endlocalize %}", ctx) == "66.666"
            @test t("{% load l10n %}{% localize on %}{{ n|unlocalize }}{% endlocalize %}", ctx) == "66666"
        end
        @test t("{% load l10n %}{% localize on %}{{ b }}{% endlocalize %}", Dict{String,Any}("b" => true)) == "True"   # (booleans aren't numbers)
        @test_throws TemplateSyntaxError Template("{% load l10n %}{% localize maybe %}{% endlocalize %}")   # test_localize_templatetag_invalid
        @test_throws TemplateSyntaxError Template("{% load l10n %}{% localize on off %}{% endlocalize %}")
    end
    with_language("ru") do                                                                # (Russian: a non-breaking space between thousands)
        override_settings(USE_THOUSAND_SEPARATOR = true) do
            @test Juango.number_format(1234567) == "1 234 567"
        end
    end
    # #436: English's DATE_FORMAT and DATETIME_FORMAT (test_l10n_enabled)
    with_language("en") do
        @test Juango.get_format("DATETIME_FORMAT") == "N j, Y, P"
        @test Juango.localize(d) == "Dec. 31, 2009" && Juango.localize(dt) == "Dec. 31, 2009, 8:50 p.m."
        @test t("{% load l10n %}{% localize on %}{{ dt }}{% endlocalize %}", Dict("dt" => dt)) == "Dec. 31, 2009, 8:50 p.m."
        @test t("{{ dt|date:\"SHORT_DATETIME_FORMAT\" }}", Dict("dt" => dt)) == "12/31/2009 8:50 p.m."
        @test Juango.format_date(DateTime(2009, 12, 31, 12, 0), Juango.get_format("DATETIME_FORMAT")) == "Dec. 31, 2009, noon"
    end
    # #436: Spanish month names (test_sub_locales: es-us falls back to es), and the other languages'
    with_language("es-us") do
        @test Juango.format_date(d, Juango.get_format("DATE_FORMAT")) == "31 de diciembre de 2009"
    end
    with_language("es") do
        @test Juango.localize(d) == "31 de diciembre de 2009" && Juango.localize(dt) == "31 de diciembre de 2009 a las 20:50"
        @test t("{{ d|date:\"YEAR_MONTH_FORMAT\" }}", Dict("d" => d)) == "diciembre de 2009"
        @test t("{{ d|date:\"MONTH_DAY_FORMAT\" }}", Dict("d" => d)) == "31 de diciembre"
        @test t("{{ d|date:\"D l M b N E\" }}", Dict("d" => d)) == "jue jueves Dic dic dic. diciembre"
    end
    with_language("it") do                                                                # (Django's d F Y, and its capitals)
        @test Juango.format_date(Date(2009, 12, 3), Juango.get_format("DATE_FORMAT")) == "03 Dicembre 2009"
        @test Juango.format_date(dt, Juango.get_format("DATETIME_FORMAT")) == "Giovedì 31 Dicembre 2009 20:50"
    end
    with_language("fr") do
        @test Juango.localize(d) == "31 décembre 2009"
    end
    with_language("nl") do
        @test Juango.localize(d) == "31 december 2009"
    end
    with_language("pt") do
        @test Juango.localize(d) == "31 de Dezembro de 2009"
    end
    with_language("ru") do                                                                # (E: the genitive, "alt. month")
        @test Juango.localize(d) == "31 декабря 2009 г." && t("{{ d|date:\"YEAR_MONTH_FORMAT\" }}", Dict("d" => d)) == "Декабрь 2009 г."
    end
    with_language("pl") do
        @test Juango.localize(d) == "31 grudnia 2009" && t("{{ d|date:\"YEAR_MONTH_FORMAT\" }}", Dict("d" => d)) == "Grudzień 2009"
    end
    with_language("sv") do
        @test Juango.localize(d) == "31 december 2009"
    end
    # #440: the other languages of LANGUAGES: Japanese, Simplified Chinese, Arabic and Brazilian Portuguese
    with_language("ja") do
        @test Juango.localize(d) == "2009年12月31日" && Juango.localize(dt) == "2009年12月31日20:50"
        @test t("{{ d|date:\"l D F\" }}", Dict("d" => d)) == "木曜日 木 12月"
    end
    with_language("zh-hans") do
        @test Juango.localize(d) == "2009年12月31日" && Juango.localize(dt) == "2009年12月31日 20:50"
        @test t("{{ d|date:\"l F\" }}", Dict("d" => d)) == "星期四 十二月"
        override_settings(USE_THOUSAND_SEPARATOR = true) do                              # (groups of four, no separator)
            @test Juango.get_format("NUMBER_GROUPING") == 4 && Juango.get_format("THOUSAND_SEPARATOR") == ""
        end
        f = Form([:d => DateField(), :dt => DateTimeField()]; data = Dict("d" => "2009/12/31", "dt" => "2009/12/31 20:50"))
        @test is_valid(f) && cleaned_data(f)[:d] == d && cleaned_data(f)[:dt] == dt
    end
    with_language("ar") do
        @test Juango.localize(d) == "31 ديسمبر، 2009" && t("{{ dt|time:\"TIME_FORMAT\" }}", Dict("dt" => dt)) == "8:50 م"
        @test t("{{ d|date:\"l\" }}", Dict("d" => d)) == "الخميس"
    end
    with_language("pt-br") do                                                             # (pt_BR's names over pt's)
        @test Juango.localize(d) == "31 de Dezembro de 2009"
        @test t("{{ d|date:\"N D\" }}", Dict("d" => Date(2009, 6, 6))) == "Junho Sab"
    end
    with_language("pt") do
        @test t("{{ d|date:\"N D\" }}", Dict("d" => Date(2009, 6, 6))) == "Jun. Sáb"
    end
    with_language("de") do                                                                # (Django's names: nachm., Mitternacht)
        @test t("{{ dt|date:\"a A\" }}", Dict("dt" => dt)) == "nachm. nachm."
        @test t("{{ dt|date:\"P\" }}", Dict("dt" => DateTime(2009, 12, 31))) == "Mitternacht"
        @test t("{{ d|date:\"M b N\" }}", Dict("d" => Date(2009, 10, 1))) == "Okt Okt Okt."
    end
    # #444: Django's other locales, though not in LANGUAGES: their names and formats; a country's over its language's
    with_language("ko") do
        @test Juango.localize(d) == "2009년 12월 31일" && t("{{ d|date:\"l\" }}", Dict("d" => d)) == "목요일"
    end
    with_language("hu") do
        @test Juango.localize(d) == "2009. december 31." && Juango.get_format("SHORT_DATE_FORMAT") == "Y.m.d."
        f = Form([:d => DateField()]; data = Dict("d" => "2009.12.31."))
        @test is_valid(f) && cleaned_data(f)[:d] == d
    end
    with_language("en-gb") do
        @test Juango.localize(d) == "31 Dec 2009" && Juango.get_format("FIRST_DAY_OF_WEEK") == 1
        f = Form([:d => DateField()]; data = Dict("d" => "31/12/2009"))
        @test is_valid(f) && cleaned_data(f)[:d] == d
    end
    with_language("zh-hant") do                                                           # (traditional names, zh_Hant's formats)
        @test t("{{ d|date:\"l F\" }}", Dict("d" => d)) == "星期四 十二月" && Juango.localize(d) == "2009年12月31日"
    end
    @test Juango.get_format("THOUSAND_SEPARATOR", "de-ch") == " " && Juango.get_format("DATE_FORMAT", "de-ch") == "j. F Y"
    @test Juango.get_format("THOUSAND_SEPARATOR", "de-at") == "."                        # (no module of its own: German's)
    with_language("es-ve") do                                                             # (es_VE: its own names, Spanish's formats)
        @test Juango.localize(d) == "31 de Diciembre de 2009"
    end
    @test Juango.get_format("DATE_FORMAT", "sw") == "N j, Y"                              # (Django has no formats for Swahili)
    @test get_language_info("sw").name == "Swahili" && get_language_info("ckb").bidi
    for loc in readdir(Juango.BUILTIN_LOCALE_DIR)                                         # (every catalogue parses, with its plural rule)
        c = Juango.catalog(Juango.to_language(loc))
        @test (loc, all(n -> 0 <= c.plural(n) < c.nplurals, 0:120)) == (loc, true)
    end
    # #436: every language's formats, as Django's conf/locale/<lang>/formats.py
    ig_django_formats = Dict(
        "en" => ("N j, Y", "N j, Y, P", "m/d/Y", "m/d/Y P", "P", "F j", "F Y", ".", ",", 3, 0),
        "de" => ("j. F Y", "j. F Y H:i", "d.m.Y", "d.m.Y H:i", "H:i", "j. F", "F Y", ",", ".", 3, 1),
        "fr" => ("j F Y", "j F Y H:i", "d/m/Y", "d/m/Y H:i", "H:i", "j F", "F Y", ",", " ", 3, 1),
        "es" => ("j \\d\\e F \\d\\e Y", "j \\d\\e F \\d\\e Y \\a \\l\\a\\s H:i", "d/m/Y", "d/m/Y H:i", "H:i",
                 "j \\d\\e F", "F \\d\\e Y", ",", " ", 3, 1),
        "it" => ("d F Y", "l d F Y H:i", "d/m/Y", "d/m/Y H:i", "H:i", "j F", "F Y", ",", ".", 3, 1),
        "nl" => ("j F Y", "j F Y H:i", "j-n-Y", "j-n-Y H:i", "H:i", "j F", "F Y", ",", ".", 3, 1),
        "pt" => ("j \\d\\e F \\d\\e Y", "j \\d\\e F \\d\\e Y à\\s H:i", "d/m/Y", "d/m/Y H:i", "H:i", "j \\d\\e F",
                 "F \\d\\e Y", ",", ".", 3, 0),
        "ru" => ("j E Y г.", "j E Y г. G:i", "d.m.Y", "d.m.Y H:i", "G:i", "j F", "F Y г.", ",", " ", 3, 1),
        "pl" => ("j E Y", "j E Y H:i", "d-m-Y", "d-m-Y  H:i", "H:i", "j E", "F Y", ",", " ", 3, 1),
        "sv" => ("j F Y", "j F Y H:i", "Y-m-d", "Y-m-d H:i", "H:i", "j F", "F Y", ",", " ", 3, 1),
        "ja" => ("Y年n月j日", "Y年n月j日G:i", "Y/m/d", "Y/m/d G:i", "G:i", "n月j日", "Y年n月", ".", ",", 3, 0),
        "zh-hans" => ("Y年n月j日", "Y年n月j日 H:i", "Y年n月j日", "Y年n月j日 H:i", "H:i", "m月j日", "Y年n月", ".", "", 4, 1),
        # (Django's ar has no DATETIME_FORMAT, SHORT_DATETIME_FORMAT, NUMBER_GROUPING or FIRST_DAY_OF_WEEK: the global ones)
        "ar" => ("j F، Y", "N j, Y, P", "d\u200f/m\u200f/Y", "m/d/Y P", "g:i A", "j F", "F Y", ",", ".", 0, 0),
        "pt-br" => ("j \\d\\e F \\d\\e Y", "j \\d\\e F \\d\\e Y à\\s H:i", "d/m/Y", "d/m/Y H:i", "H:i", "j \\d\\e F",
                    "F \\d\\e Y", ",", ".", 3, 0))
    ig_format_names = ("DATE_FORMAT", "DATETIME_FORMAT", "SHORT_DATE_FORMAT", "SHORT_DATETIME_FORMAT", "TIME_FORMAT", "MONTH_DAY_FORMAT",
                       "YEAR_MONTH_FORMAT", "DECIMAL_SEPARATOR", "THOUSAND_SEPARATOR", "NUMBER_GROUPING", "FIRST_DAY_OF_WEEK")
    for (lang, vals) in ig_django_formats, (name, v) in zip(ig_format_names, vals)
        @test (lang, name, Juango.get_format(name, lang)) == (lang, name, v)
    end
    ig_date_inputs = Dict("en" => ["%Y-%m-%d", "%m/%d/%Y", "%m/%d/%y", "%b %d %Y", "%b %d, %Y", "%d %b %Y", "%d %b, %Y", "%B %d %Y",
                                   "%B %d, %Y", "%d %B %Y", "%d %B, %Y"],
                          "de" => ["%d.%m.%Y", "%d.%m.%y", "%Y-%m-%d"], "fr" => ["%d/%m/%Y", "%d/%m/%y", "%Y-%m-%d"],
                          "it" => ["%d/%m/%Y", "%Y/%m/%d", "%d-%m-%Y", "%Y-%m-%d", "%d-%m-%y", "%d/%m/%y"],
                          "pl" => ["%d.%m.%Y", "%d.%m.%y", "%y-%m-%d", "%Y-%m-%d"], "sv" => ["%Y-%m-%d", "%m/%d/%Y", "%m/%d/%y"],
                          "pt-br" => ["%d/%m/%Y", "%d/%m/%y", "%Y-%m-%d"], "pt" => ["%Y-%m-%d", "%d/%m/%Y", "%d/%m/%y"],
                          "zh-hans" => ["%Y/%m/%d", "%Y-%m-%d", "%Y年%n月%j日"])
    for (lang, v) in ig_date_inputs                                                     # (with ISO 8601's, as Django's get_format)
        @test (lang, Juango.get_format("DATE_INPUT_FORMATS", lang)) == (lang, v)
    end
    @test Juango.get_format("DATETIME_INPUT_FORMATS", "de") == ["%d.%m.%Y %H:%M:%S", "%d.%m.%Y %H:%M:%S.%f", "%d.%m.%Y %H:%M",
                                                               "%Y-%m-%d %H:%M:%S", "%Y-%m-%d %H:%M:%S.%f", "%Y-%m-%d %H:%M", "%Y-%m-%d"]
    @test Juango.get_format("TIME_INPUT_FORMATS", "nl") == ["%H:%M:%S", "%H:%M:%S.%f", "%H.%M:%S", "%H.%M:%S.%f", "%H.%M", "%H:%M"]
    @test Juango.get_format("TIME_INPUT_FORMATS", "de") == ["%H:%M:%S", "%H:%M:%S.%f", "%H:%M"]
    with_language("nl") do                                                                # (Dutch times with a dot)
        f = Form([:t => TimeField(), :dt => DateTimeField()]; data = Dict("t" => "20.50", "dt" => "31-12-2009 20.50"))
        @test is_valid(f) && cleaned_data(f)[:t] == Dates.Time(20, 50) && cleaned_data(f)[:dt] == DateTime(2009, 12, 31, 20, 50)
    end
    with_language("fr") do                                                                # (French dates: not with dots, as Django's)
        @test !is_valid(Form([:d => DateField()]; data = Dict("d" => "31.12.2009")))
    end
    # Django's zh_Hans and zh_Hant "%Y年%n月%j日" ('2016年9月5日'): Django's strptime can't read %n and skips the
    # format; Juango reads it as the month and day, one digit or two (#449)
    for lang in ("zh-hans", "zh-hant")
        with_language(lang) do
            @test Juango.parse_input_datetime("2016年9月5日", :date) == Date(2016, 9, 5)
            @test Juango.parse_input_datetime("2016年09月05日", :date) == Date(2016, 9, 5)
            @test Juango.parse_input_datetime("2016年12月31日", :date) == Date(2016, 12, 31)
            @test Juango.parse_input_datetime("2016/09/05", :date) == Date(2016, 9, 5)
            @test Juango.parse_input_datetime("2016年9月5日 14:45", :datetime) == DateTime(2016, 9, 5, 14, 45)
            @test Juango.parse_input_datetime("2016年9月5日 20:45:29", :datetime) == DateTime(2016, 9, 5, 20, 45, 29)
            # (zh-hant's list is Django's, with "%Y年%n月%j日 %H:%n:%S.%f", %n for the minutes: a typo Juango keeps. A format
            # giving a field twice is refused, as Python's strptime refuses it, so zh-hant doesn't read this one; zh-hans's
            # list is Juango's own, with %H:%M:%S.%f.)
            @test Juango.strftime_dateformat("%Y年%n月%j日 %H:%n:%S.%f") === nothing && Juango.strftime_dateformat("%d/%m/%d") === nothing
            @test Juango.parse_input_datetime("2016年9月5日 20:45:29.000200", :datetime) ==
                  (lang == "zh-hans" ? DateTime(2016, 9, 5, 20, 45, 29) : nothing)
            @test Juango.parse_input_datetime("2016/09/05 20:45:29.000200", :datetime) == DateTime(2016, 9, 5, 20, 45, 29)
            @test Juango.parse_input_datetime("2016年13月5日", :date) === nothing
            f = Form([:d => DateField(), :dt => DateTimeField()]; data = Dict("d" => "2016年9月5日", "dt" => "2016年9月5日 14:45"))
            @test is_valid(f) && cleaned_data(f)[:d] == Date(2016, 9, 5) && cleaned_data(f)[:dt] == DateTime(2016, 9, 5, 14, 45)
        end
    end
    @test Juango.parse_input_datetime("2016年9月5日", :date; formats = ["%Y年%n月%j日"]) == Date(2016, 9, 5)
    # Django's LANG_INFO aliases: get_language_info follows their fallback (#449)
    for (alias, target, name) in (("zh-cn", "zh-hans", "Simplified Chinese"), ("zh-tw", "zh-hant", "Traditional Chinese"),
                                  ("zh-hk", "zh-hant", "Traditional Chinese"), ("zh-mo", "zh-hant", "Traditional Chinese"),
                                  ("zh-my", "zh-hans", "Simplified Chinese"), ("zh-sg", "zh-hans", "Simplified Chinese"))
        i = get_language_info(alias)
        @test (alias, i.code, i.name, i.bidi) == (alias, target, name, false)
    end
    @test get_language_info("zh_CN").name_local == "简体中文" && get_language_info("zh-TW").name_local == "繁體中文"
    @test (try get_language_info("zh"); false catch e; e isa KeyError end)       # (no plain zh, as Django's)
    # but get_format doesn't follow them, as Django's: it tries zh_CN's formats, then zh's, and Django has neither (only
    # zh_Hans and zh_Hant), so an alias (or plain zh) gets the settings' formats. A request in zh-CN is in zh-hans, since
    # get_supported_language_variant follows the alias (django_i18n.jl), so its formats are zh-hans' (#453).
    for alias in ("zh-cn", "zh-tw", "zh-hk", "zh-mo", "zh-my", "zh-sg", "zh", "zh-hant-tw", "zh-hans-cn")
        @test (alias, Juango.get_format("DATE_FORMAT", alias), Juango.get_format("THOUSAND_SEPARATOR", alias),
               Juango.get_format("NUMBER_GROUPING", alias), Juango.get_format("DATE_INPUT_FORMATS", alias)) ==
              (alias, "N j, Y", ",", 0, Juango.get_format("DATE_INPUT_FORMATS", "xx"))
    end
    for (code, target) in (("zh-Hans", "zh-hans"), ("ZH-HANT", "zh-hant"), ("zh-hant", "zh-hant"))
        @test Juango.get_format("DATE_FORMAT", code) == "Y年n月j日" && Juango.get_format("NUMBER_GROUPING", code) == 4
        @test Juango.get_format("DATE_INPUT_FORMATS", code) == ["%Y/%m/%d", "%Y-%m-%d", "%Y年%n月%j日"]
    end
    # zh-hant's DATETIME_INPUT_FORMATS are Django's, typo and all ("%H:%n" for the minutes, still on Django's main)
    @test Juango.get_format("DATETIME_INPUT_FORMATS", "zh-hant")[end-1:end] == ["%Y年%n月%j日 %H:%n:%S.%f", "%Y-%m-%d"]
    # not translated: Django's 90-odd locale format modules (iter_format_modules), the
    # USE_L10N deprecation tests, the admin's JavaScript input formats, localized form widgets (forms tests)
end

# tests/i18n/other/locale and other2/locale's format modules, as Julia modules (FORMAT_MODULE_PATH, #510)
module DifOtherLocale
    module fr
        const CUSTOM_DAY_FORMAT = "d/m/Y CUSTOM"
    end
    module de
        const DATE_FORMAT = "d.m.Y"
        const DECIMAL_SEPARATOR = "!"
        const DATE_INPUT_FORMATS = ["%d/%m/%Y!"]
    end
end
module DifOther2Locale
    module de
        const DATE_FORMAT = "Y-m-d"
        const SHORT_DATE_FORMAT = "d.m.y"
    end
    module pt_BR
        const DATE_FORMAT = "j/n/Y BR"
    end
end

@testset "django i18n: FORMAT_MODULE_PATH (#510)" begin
    # test_get_custom_format
    override_settings(FORMAT_MODULE_PATH = DifOtherLocale) do
        with_language("fr") do
            @test Juango.get_format("CUSTOM_DAY_FORMAT") == "d/m/Y CUSTOM"
        end
        @test Juango.get_format("CUSTOM_DAY_FORMAT", "en") == "CUSTOM_DAY_FORMAT"      # (not the language's: the name back)
    end
    # test_iter_format_modules: the project's modules first, in order, then Juango's own
    override_settings(FORMAT_MODULE_PATH = [DifOtherLocale, DifOther2Locale]) do
        with_language("de-at") do
            @test Juango.get_format("DATE_FORMAT") == "d.m.Y"                       # (other's, the first)
            @test Juango.get_format("SHORT_DATE_FORMAT") == "d.m.y"                # (other2's: other has none)
            @test Juango.get_format("THOUSAND_SEPARATOR") == "."                          # (Juango's de)
            @test Juango.get_format("DECIMAL_SEPARATOR") == "!"
            # numbers and dates shown, and the input formats (with ISO 8601's added, as Django's)
            @test Juango.number_format(1.5) == "1!5"
            @test Juango.get_format("DATE_INPUT_FORMATS") == ["%d/%m/%Y!", "%Y-%m-%d"]
            @test Juango.localize(Date(2009, 12, 31)) == "31.12.2009"
        end
        # a country's module before its language's
        @test Juango.get_format("DATE_FORMAT", "pt-br") == "j/n/Y BR" && Juango.get_format("DATE_FORMAT", "pt") == Juango.get_format("DATE_FORMAT", "pt") != "j/n/Y BR"
    end
    # a dict works as well
    override_settings(FORMAT_MODULE_PATH = Dict("de" => Dict("DATE_FORMAT" => "Y|m|d"))) do
        @test Juango.get_format("DATE_FORMAT", "de") == "Y|m|d" && Juango.get_format("DECIMAL_SEPARATOR", "de") == ","
    end
    # and without one, Juango's (test_iter_format_modules' default)
    @test Juango.get_format("DATE_FORMAT", "de") == "j. F Y" && Juango.get_format("CUSTOM_DAY_FORMAT", "fr") == "CUSTOM_DAY_FORMAT"
end

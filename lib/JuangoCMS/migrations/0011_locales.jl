# Locales, and pages' locale and translation key (Wagtail's wagtailcore 0053_locale_model, 0054_initial_locale,
# 0055_page_locale_fields and 0056_page_locale_fields_populate): the default locale (LANGUAGE_CODE's content language),
# which every existing page gets, each with a translation key of its own.
using Juango.Migrations
import Juango, JuangoCMS

Migration(
    dependencies = [("cms", "0010_workflows")],
    operations = [
        CreateModel("cms_locale"; model = "Locale", columns = [
            Column("language_code", :string; max_length = 100, unique = true),
        ]),
        AddField("cms_page", Column("translation_key", :uuid; null = true)),
        AddField("cms_page", Column("locale_id", :fk; null = true, index = true, references = "cms_locale")),
        RunJulia(apps -> begin
                     L = get_model(apps, "cms", "Locale")
                     P = get_model(apps, "cms", "Page")
                     code = try
                         JuangoCMS.get_supported_content_language_variant(Juango.settings.LANGUAGE_CODE)
                     catch e
                         e isa KeyError || rethrow()
                         lowercase(string(Juango.settings.LANGUAGE_CODE))
                     end
                     ls = collect(filter(L; language_code = code))
                     loc = isempty(ls) ? create(L; language_code = code) : ls[1]
                     for r in collect(objects(P))
                         update!(P, (id = r.id,); translation_key = string(Juango.uuid4()), locale_id = loc.id)
                     end
                 end,
                 apps -> nothing),
        AlterField("cms_page", Column("translation_key", :uuid)),
        AlterField("cms_page", Column("locale_id", :fk; index = true, references = "cms_locale")),
        AlterUniqueTogether("cms_page", [["translation_key", "locale_id"]]),
    ],
)

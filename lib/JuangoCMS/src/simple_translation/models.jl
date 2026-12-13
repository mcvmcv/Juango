# Simple translation's model (Wagtail's wagtail.contrib.simple_translation SimpleTranslation): a table of nothing, for
# the `cmssimpletranslation.submit_translation` permission.

"The model of simple translation's permission, \"Can submit translations\" (`cmssimpletranslation.submit_translation`)."
@model struct SimpleTranslation
    Meta(table = "cmssimpletranslation_simpletranslation", app_label = "cmssimpletranslation", default_permissions = String[],
         permissions = [("submit_translation", "Can submit translations")])
end

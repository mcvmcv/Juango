# Simple translation's model (Wagtail's simple_translation SimpleTranslation): its permission's table.
using Juango.Migrations

Migration(
    dependencies = [("cms", "0011_locales")],
    operations = [
        CreateModel("cmssimpletranslation_simpletranslation"; model = "SimpleTranslation", columns = Column[]),
    ],
)

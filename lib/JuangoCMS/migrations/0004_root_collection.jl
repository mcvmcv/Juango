# The root collection, which images go in by default (Wagtail's wagtailcore 0025_collection_initial_data).
using Juango.Migrations

Migration(
    dependencies = [("cms", "0003_images")],
    operations = [
        RunJulia(apps -> begin
                     C = get_model(apps, "cms", "Collection")
                     isempty(collect(filter(C; depth = 1))) && create(C; name = "Root", path = "0001", depth = 1, numchild = 0)
                 end,
                 apps -> foreach(delete!, filter(get_model(apps, "cms", "Collection"); path = "0001"))),
    ],
)

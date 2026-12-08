# The tree's root, a home page under it and the default site serving it (Wagtail's wagtailcore 0002_initial_data).
using Juango.Migrations

Migration(
    dependencies = [("cms", "0001_initial")],
    operations = [
        RunJulia(apps -> begin
                     CT = get_model(apps, "contenttypes", "ContentType")
                     P = get_model(apps, "cms", "Page")
                     S = get_model(apps, "cms", "Site")
                     cts = collect(filter(CT; app_label = "cms", model = "page"))
                     ct = isempty(cts) ? create(CT; app_label = "cms", model = "page") : cts[1]
                     create(P; title = "Root", draft_title = "Root", slug = "root", content_type_id = ct.id,
                            path = "0001", depth = 1, numchild = 1, url_path = "/")
                     home = create(P; title = "Welcome to your new JuangoCMS site!", draft_title = "Welcome to your new JuangoCMS site!",
                                   slug = "home", content_type_id = ct.id, path = "00010001", depth = 2, numchild = 0,
                                   url_path = "/home/")
                     create(S; hostname = "localhost", root_page_id = home.id, is_default_site = true)
                 end,
                 apps -> begin
                     foreach(delete!, filter(get_model(apps, "cms", "Site"); hostname = "localhost"))
                     foreach(delete!, sort!(collect(filter(get_model(apps, "cms", "Page"); path__in = ["0001", "00010001"])); by = r -> -length(r.path)))
                 end),
    ],
)

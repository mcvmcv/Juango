# The default groups, as Wagtail's migrations leave them (wagtailcore 0002_initial_data, 0005 and 0045's lock and unlock,
# wagtailadmin 0001's access_admin, wagtailimages and wagtaildocs 0002_initial_data, 0006/0012's collection permissions
# and 0011/0023's choose permissions): "Moderators" (add, change, publish, lock and unlock pages at the root) and
# "Editors" (add and change pages at the root), both with the editor's access, the image and document permissions
# (add, change, delete, choose), and add, change and choose images and documents at the root collection. 0010_workflows'
# Moderators group, made bare when it was missing, gets its permissions here. As Wagtail's, the reversal keeps them.
using Juango.Migrations

Migration(
    dependencies = [("auth", "0001_initial"), ("contenttypes", "0001_initial"), ("cms", "0012_reference_index")],
    operations = [
        RunJulia(apps -> begin
                     CT = get_model(apps, "contenttypes", "ContentType")
                     G = get_model(apps, "auth", "Group")
                     Perm = get_model(apps, "auth", "Permission")
                     GP = get_model(apps, "auth", "Group_permissions")
                     P = get_model(apps, "cms", "Page")
                     C = get_model(apps, "cms", "Collection")
                     GPP = get_model(apps, "cms", "GroupPagePermission")
                     GCP = get_model(apps, "cms", "GroupCollectionPermission")
                     get_or_create(M; kw...) = (rs = collect(filter(M; kw...)); isempty(rs) ? create(M; kw...) : rs[1])
                     ct(model) = get_or_create(CT; app_label = "cms", model = model)
                     function perm(codename, model, name)
                         c = ct(model)
                         rs = collect(filter(Perm; content_type_id = c.id, codename = codename))
                         isempty(rs) ? create(Perm; content_type_id = c.id, codename = codename, name = name) : rs[1]
                     end
                     page_perm(t) = perm(t * "_page", "page", "Can $t page")
                     moderators = get_or_create(G; name = "Moderators")
                     editors = get_or_create(G; name = "Editors")
                     roots = collect(filter(P; depth = 1))
                     for (g, types) in ((moderators, ("add", "change", "publish", "lock", "unlock")), (editors, ("add", "change")))
                         isempty(roots) && break
                         for t in types
                             get_or_create(GPP; group_id = g.id, page_id = roots[1].id, permission_id = page_perm(t).id)
                         end
                     end
                     group_perms = Any[perm("access_admin", "page", "Can access the CMS editor")]
                     for model in ("image", "document"), verb in ("add", "change", "delete", "choose")
                         push!(group_perms, perm("$(verb)_$model", model, "Can $verb $model"))
                     end
                     root_collections = collect(filter(C; depth = 1))
                     for g in (moderators, editors)
                         for p in group_perms
                             get_or_create(GP; group_id = g.id, permission_id = p.id)
                         end
                         isempty(root_collections) && continue
                         for model in ("image", "document"), verb in ("add", "change", "choose")
                             get_or_create(GCP; group_id = g.id, collection_id = root_collections[1].id,
                                           permission_id = perm("$(verb)_$model", model, "Can $verb $model").id)
                         end
                     end
                 end,
                 apps -> nothing),
    ],
)

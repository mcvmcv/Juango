# The index entries deleted or changed since MySQL's FULLTEXT indexes were last rebuilt (#472): `update_index` rebuilds
# them (OPTIMIZE TABLE, which blocks writes to the table) only when there are many. The changes made before this
# migration aren't known: on MySQL they're taken to be the entries there, so the next `update_index` optimizes.
using Juango.Migrations
import JuangoCMS

Migration(
    dependencies = [("cmssearch", "0005_blank_state")],
    operations = [
        CreateModel("cmssearch_indexentrychange"; model = "IndexEntryChange", columns = [
            Column("entries", :int; default = 1),
        ]),
        RunJulia(() -> JuangoCMS.seed_fulltext_changes!(), () -> nothing),
    ],
)

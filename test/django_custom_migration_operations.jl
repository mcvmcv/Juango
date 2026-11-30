# Django's custom_migration_operations (#313): Django's support module of operations a project writes itself
# (Operation subclasses with state_forwards, database_forwards and database_backwards, describe and
# deconstruct), used by its migration writer and executor tests. Juango's counterpart: a struct of your own
# `<: Juango.Migrations.Operation` with methods of `forwards`, `backwards`, `state_forwards!` and `describe`,
# run by `migrate`, shown by `sqlmigrate`, left alone by the optimizer and written by the migration writer.
# julia --project=test test/django_custom_migration_operations.jl   (see setup.jl)
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

module DcmoOps                                     # the project's own operations
import Juango
const M = Juango.Migrations
"SQL each way; no change to the models' state."
struct InsertNote <: M.Operation
    text::String
end
M.forwards(op::InsertNote, b, from, to, deferred) = Any["INSERT INTO \"dcmo_note\" (\"text\") VALUES ('$(op.text)')"]
M.backwards(op::InsertNote, b, from, to, deferred) = Any["DELETE FROM \"dcmo_note\" WHERE \"text\" = '$(op.text)'"]
M.describe(op::InsertNote) = "Insert the note $(op.text)"
"A Julia function forwards, and no backwards: irreversible."
struct Touch <: M.Operation
    n::Int
end
const TOUCHED = Ref(0)
M.forwards(op::Touch, b, from, to, deferred) = Any[() -> (TOUCHED[] += op.n)]
"A column added, its state change included (so makemigrations sees the model's field as there)."
struct AddTextColumn <: M.Operation
    table::String
    column::String
end
added(op::AddTextColumn) = M.AddField(op.table, M.Column(op.column, :string; null = true))
M.state_forwards!(op::AddTextColumn, st, app) = M.state_forwards!(added(op), st, app)
M.forwards(op::AddTextColumn, b, from, to, deferred) = M.forwards(added(op), b, from, to, deferred)
M.backwards(op::AddTextColumn, b, from, to, deferred) = M.backwards(added(op), b, from, to, deferred)
"Nothing defined."
struct NoForwards <: M.Operation end
end

@testset "django custom_migration_operations: operations of your own" begin
    M = Juango.Migrations
    dir = mktempdir()
    configure!(MIGRATION_MODULES = Dict("dcmo" => dir))
    quiet(f) = redirect_stdout(f, devnull)
    capture(f) = (p = Pipe(); r = redirect_stdout(f, p); close(p.in); r)
    writemig(name, src) = write(joinpath(dir, name * ".jl"), src)
    notes() = sort([r[:text] for r in Juango.execute("SELECT \"text\" FROM \"dcmo_note\"")])
    cols() = Set(Juango.table_columns(Juango.backend(), "dcmo_note"))
    try
        @eval @model struct DcmoNote
            text = CharField(max_length = 40)
            Meta(table = "dcmo_note", app_label = "dcmo")
        end
        quiet(() -> makemigrations(app = "dcmo", questioner = _ -> false))
        # the writer: a constructor by its full name, from the fields (Django's deconstruct)
        @test M.op_code(DcmoOps.InsertNote("hi")) == "Main.DcmoOps.InsertNote(\"hi\")"
        @test M.op_code(DcmoOps.AddTextColumn("dcmo_note", "extra")) == "Main.DcmoOps.AddTextColumn(\"dcmo_note\", \"extra\")"
        writemig("0002_custom", """
        Migration(
            dependencies = [("dcmo", "0001_initial")],
            operations = [
                $(M.op_code(DcmoOps.InsertNote("hi"))),
                Main.DcmoOps.AddTextColumn("dcmo_note", "extra"),
            ],
        )
        """)
        m = M.load_migration(joinpath(dir, "0002_custom.jl"), "dcmo")
        @test m.operations[1] == DcmoOps.InsertNote("hi") && M.describe(m.operations[1]) == "Insert the note hi"
        @test M.describe(m.operations[2]) == "Custom operation AddTextColumn"            # (the default description)
        @test occursin("INSERT INTO \"dcmo_note\"", M.sqlmigrate("dcmo", "0002"))
        out = capture(() -> migrate(app = "dcmo"))
        @test notes() == ["hi"] && "extra" in cols()
        # its state change: the model with the column needs no new migration
        Juango.unregister_model!(DcmoNote)
        @eval @model struct DcmoNote2
            text = CharField(max_length = 40)
            extra = TextField(null = true)
            Meta(table = "dcmo_note", name = "DcmoNote", app_label = "dcmo")
        end
        pm = quiet(() -> makemigrations(app = "dcmo", questioner = _ -> false))
        isempty(pm) || (println(read(pm[1], String)); rm(pm[1]))
        @test isempty(pm)
        # backwards: its own SQL, and its state change undone
        quiet(() -> migrate(app = "dcmo", target = "0001"))
        @test isempty(notes()) && !("extra" in cols())
        quiet(() -> migrate(app = "dcmo"))
        # no backwards: irreversible, as RunJulia without a reverse function
        writemig("0003_touch", """
        Migration(dependencies = [("dcmo", "0002_custom")], operations = [Main.DcmoOps.Touch(5)])
        """)
        quiet(() -> migrate(app = "dcmo"))
        @test DcmoOps.TOUCHED[] == 5
        @test_throws M.IrreversibleError quiet(() -> migrate(app = "dcmo", target = "0002"))
        # the optimizer moves and folds nothing across one, even on a table created next to it
        ops = M.Operation[M.CreateModel("dcmo_x"; columns = [M.Column("a", :int)]), DcmoOps.AddTextColumn("dcmo_x", "b"),
                          M.AddField("dcmo_x", M.Column("c", :int; null = true))]
        opt = M.optimize_operations(ops, Juango.SchemaState(), "dcmo")
        @test length(opt) == 3 && opt[2] == DcmoOps.AddTextColumn("dcmo_x", "b")
        # an operation without forwards says so
        @test_throws M.MigrationError M.forwards(DcmoOps.NoForwards(), Juango.backend(), Juango.SchemaState(), Juango.SchemaState(), Any[])
    finally
        try quiet(() -> migrate(app = "dcmo", target = "zero", fake = true)) catch end
        Juango.backend() isa Any && Juango.table_exists(Juango.backend(), "dcmo_note") && Juango.execute("DROP TABLE \"dcmo_note\"")
        foreach(Juango.unregister_model!, filter(T -> Juango.modelmeta(T).app == "dcmo", Juango.all_models()))
        configure!(MIGRATION_MODULES = Dict{String,String}())
    end
end

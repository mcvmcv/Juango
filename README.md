# Juango

**A Django-style web framework for Julia.**

Juango gives Julia the "batteries included" workflow from Django. If you know Django, you already know most of it:

| Django | Juango |
|---|---|
| `urls.py`, `path("posts/<int:id>/", view, name=...)` | `path("posts/<int:id>/", view; name=...)` |
| `reverse("blog:detail", kwargs={...})` | `reverse_url("blog:detail"; id=3)` |
| Django template language | Same syntax: `{% extends %}`, `{% block %}`, `{{ x\|date:"Y" }}`, autoescape… |
| `class Post(models.Model)` | `@model struct Post ... end` |
| `Post.objects.filter(title__icontains="x")` | `filter(Post; title__icontains="x")` |
| `Q(a=1) \| ~Q(b=2)` | `Q(a=1) \| !Q(b=2)` |
| `forms.Form`, `ModelForm` | `@form`, `ModelForm(Post; ...)` |
| sessions, auth, `@login_required`, CSRF, messages | sessions, auth, `login_required(view)`, CSRF, messages |
| `ListView`, `DetailView`, `CreateView`... | same names |
| `django.contrib.admin` | `Admin.register!(Post; list_display=..., search_fields=...)` |
| `manage.py makemigrations / migrate / showmigrations / sqlmigrate` | `manage.jl makemigrations / migrate / showmigrations / sqlmigrate` |
| `manage.py runserver / createsuperuser` | `manage.jl runserver / createsuperuser` |
| `django.test.Client` | `Client()` (from `using Juango.Testing`) |

`using Juango` brings in the everyday API: settings, requests and responses, URLs, templates, models, fields, querysets and expressions, forms, views, auth, messages, signals, caching, mail and translations. The rest of the API is public but not exported: write `Juango.name`, or `using Juango: name`. Two areas have modules of their own that export their names, like Django's packages:

```julia
using Juango.Testing      # Client, RequestFactory, assertions, override_settings, outbox ...
using Juango.Postgres     # HStoreField, CICharField, full-text search, trigrams, ExclusionConstraint, GinIndex
```

`Juango.Admin` and `Juango.Migrations` are modules too. Functions you add methods to (`get_absolute_url`, `tattr`, `natural_key`, database routers, authentication backends) are public.

## Quick start

```julia
julia> using Juango
julia> Juango.startproject("mysite")
```

```sh
cd mysite
julia --project manage.jl makemigrations
julia --project manage.jl migrate
julia --project manage.jl createsuperuser
julia --project manage.jl runserver        # http://127.0.0.1:8000/  and  /admin/
```

`startproject("mysite"; target = ".")` fills an existing directory, such as a fresh git clone, without replacing any file in it. The new environment gets Juango the way you installed it: `Pkg.develop` of your checkout, or `Pkg.add` of the same URL and revision. Commit the generated `Manifest.toml`: it pins the versions a deployment runs. If migrations aren't applied yet, `runserver` says so when it starts.

Try the full example app:

```sh
cd examples/blog
julia --project -e 'using Pkg; Pkg.instantiate()'
julia --project manage.jl migrate
julia --project manage.jl seed             # demo user: demo / demo-pass
julia --project manage.jl runserver
```

## A tour

### Models and the ORM (SQLite)

```julia
using Juango

@model struct Author
    name  = CharField(max_length=100, unique=true)
    email = EmailField(blank=true)
end

@model struct Post
    title     = CharField(max_length=200)
    slug      = SlugField(unique=true)
    author    = ForeignKey(Author, on_delete=:CASCADE, related_name=:posts)
    body      = TextField()
    status    = CharField(max_length=1, choices=["d" => "Draft", "p" => "Published"], default="d")
    published = BooleanField(default=false)        # without a default it starts as `nothing`, as Django's
    created   = DateTimeField(auto_now_add=true)
    Meta(ordering=["-created"])
end

Base.show(io::IO, p::Post) = print(io, p.title)               # like __str__
Juango.get_absolute_url(p::Post) = reverse_url("post"; slug=p.slug)

# julia --project manage.jl makemigrations && julia --project manage.jl migrate

ann  = create(Author; name="Ann")
post = create(Post; title="Hello", slug="hello", body="...", author=ann)

post.author.name                 # FK traversal (lazy)
count(ann.posts)                 # reverse relation
filter(Post; author__name="Ann", title__icontains="hel") |> order_by("-created")
filter(Post, Q(status="p") | Q(published=true))
filter(Post, Q(container__isnull=true) ⊻ Q(material__isnull=true))   # xor: an odd number true (also in CheckConstraints)
order_by(Post, Desc(:published_at; nulls_last = true), "title")   # expressions too; NULLs placed alike on every database
order_by(objects(Post))          # no ordering at all, not even Meta.ordering (also left out of aggregate annotate queries)
contains(qs, post); post in qs     # one EXISTS query (none if qs was already fetched)
update_or_create(Post; slug = "x", defaults = Dict(:title => "new"), create_defaults = Dict(:title => "first"))
refresh!(post; fields = [:views])  # reload just these
refresh!(post; from_queryset = select_for_update(objects(Post)))   # through a queryset: lock it, select_related, only
delete!(restaurant; keep_parents = true)   # a multi-table child's own row only: its Place row stays
annotate(qs; card = JSONObject(title = :title, who = "author__name"))   # a Dict per row
values_list(Event, :data__run; flat = true)                        # a key inside a JSON field (also values, order_by)
exclude(Post; status="d")[1:10]  # slicing → LIMIT/OFFSET
get(Post; slug="hello")          # throws DoesNotExist / MultipleObjectsReturned
update!(filter(Post; author=ann); published=true)
aggregate(objects(Post), :count, :id)
get_or_create(Author; name="Bob", defaults=Dict(:email => "b@x.io"))
atomic() do                      # transaction; nested calls use savepoints
    save!(post); delete!(ann)    # on_delete decides what happens to related rows (see below)
end                              # delete! returns (total, counts): n, counts = delete!(qs), as Django's delete()
```

`Meta(...)` takes the options documented below (`ordering`, `table`, `verbose_name`, `unique_together`, `constraints`, `indexes`, `get_latest_by`, ...). Any other raises an error when the model is defined, as Django's `'class Meta' got invalid attribute(s)` (`Meta(db_table = ...)` is `table` here). A package with options of its own registers them first: `Juango.register_meta_options!(@__MODULE__, :subpage_types)`, read back with `modelmeta(T).extra[:subpage_types]`.

`Meta(required_db_vendor = "postgresql")` (`"sqlite"`, `"postgresql"` or `"mysql"`) and `Meta(required_db_features = [:supports_json_field, ...])` keep a model's table off other databases, as Django's: migrations keep the model in their state but run nothing for it there, and `sync_models!` and `flush!` skip it. `Juango.db_feature(backend(), :name)` answers for Django's feature flags (listed in `Juango.DB_FEATURES`; a name not there is a feature the database doesn't have), and `Juango.can_migrate(T)` says whether the model's table belongs on the current database. `Meta(select_on_save = true)` makes `save!` of a saved object SELECT the row first and UPDATE it only if it's there (else INSERT), as Django's, for databases or triggers whose UPDATE doesn't say whether it matched a row.

Lookups: `exact iexact contains icontains startswith istartswith endswith iendswith gt gte lt lte in isnull range year month day ne`, across relations (`author__name__iexact`) in both directions.

`on_commit(f)` runs `f()` once the current transaction commits, and drops it if the transaction (or the savepoint it was registered in) rolls back. Outside a transaction `f()` runs at once. Use it to send mail or enqueue a task only when the data it needs is saved:

```julia
atomic() do
    save!(order)
    on_commit(() -> send_mail("Order received", ...))     # robust = true logs an error instead of raising
end
```

In tests inside `rollback_after`, `capture_on_commit_callbacks(f; execute = true)` returns (and runs) the callbacks `f` registered.

More of Django's `transaction` module:
- **`atomic(f; durable = true)`** refuses to run inside another atomic block, so when it returns the work is committed. Blocks opened by `rollback_after` in tests don't count.
- **`advisory_lock("plates", year) do ... end`** runs a block in a transaction while holding a named lock, so two requests can't both read the last label number and make the same next one (PostgreSQL `pg_advisory_xact_lock`, MySQL `GET_LOCK`, a lock in the process on SQLite). `timeout = 5` gives up with an error instead of waiting.
- **`set_rollback!(true)`** rolls the innermost block back when it ends, without an exception. `get_rollback()` reads the flag.
- **`savepoint()`** returns an id for `savepoint_commit` and `savepoint_rollback`; a rollback also drops the `on_commit` callbacks registered since.
- **`set_autocommit(false)`**, then **`commit()`** and **`rollback()`**, manage a transaction by hand until `set_autocommit(true)`, which commits what's pending. `atomic` blocks inside become savepoints, and their `on_commit` callbacks run when autocommit comes back on. All three are refused inside an atomic block.
- **`execute_wrapper(wrapper) do ... end`** calls `wrapper(execute, sql, params, context)` around each statement the block runs: for blocking queries, timing them, adding comments or retrying.

The signals `connection_created` (run per-connection `SET`s; the receiver's `execute` uses the new connection), `got_request_exception`, `setting_changed`, `pre_init`/`post_init` and `class_prepared` are sent as in Django.

Add your own lookups and transforms with `Juango.register_lookup` and `Juango.register_transform` (Django's `register_lookup`). They work in `filter`, `exclude` and `Q`, across relations, and transforms chain:

```julia
Juango.register_lookup("notequal"; kinds = [:char, :text]) do lhs, rhs     # rhs is the value's placeholder
    "$lhs <> $rhs"
end
Juango.register_transform("lower"; kinds = [:char, :text]) do lhs
    "LOWER($lhs)"
end
Juango.register_transform(lhs -> "CHAR_LENGTH($lhs)", "len"; kinds = [:char, :text], output = :int)
filter(Author; name__lower__startswith = "an", name__len__gte = 3, email__notequal = "")
```

A transform registered with `bilateral = true` applies to the value too (`name__upper = "doe"` is `UPPER(name) = UPPER('doe')`, each value of an `__in` list and an `F()` alike). `field = getfield_meta(Author, :name)` registers a lookup or transform for that one field (Django's instance lookups, which take precedence over the kind's). `transform = "testyear"` registers a lookup for use right after that transform: its function may take a third argument, the column under the transform, to skip it (`(lhs, rhs, inner) -> "$inner <= ($rhs || '-12-31')::date"`). As in Django, `exact = nothing` stays `IS NULL` with an `exact` lookup registered, and a misspelt transform is "Unsupported lookup 'junk' for IntegerField or join on the field not permitted."

Lookups across relations compile to JOINs, following Django's rules:

- **Forward foreign keys** join once per path. The join is INNER when the column is NOT NULL and LEFT OUTER when it is nullable, so `Q(author__name="Ann") | Q(title="x")` still finds posts without an author.
- **Reverse relations** (`filter(Author; posts__published=true)`) add `DISTINCT`, so each author appears once.
- **Conditions in one `filter()` call must match the same related row.** `filter(Author; posts__title="x", posts__published=true)` needs one post that matches both. Chained calls, `filter(filter(Author; posts__title="x"); posts__published=true)`, may match different posts.
- **`exclude()` and `!Q(...)` use `EXISTS`**, so `exclude(Post; author__name="Ann")` keeps posts that have no author.
- **`order_by` follows foreign keys:** `order_by(qs, "author__name", "-created")`.

Avoid a query per row with `select_related` and `prefetch_related`:

```julia
posts = filter(Post; published=true) |> select_related(:author) |> prefetch_related(:comments)
for p in posts
    p.author.name          # loaded by the same query (JOIN)
    count(p.comments)      # loaded by one extra query for all posts
end
prefetch_related(objects(Author), :posts__comments)                 # follow relations further
prefetch_related(objects(Author), Prefetch(:posts; queryset=filter(Post; published=true), to_attr=:published_posts))
```

`select_related` follows forward foreign keys (`:author__profile` works too). With no names it follows every non-null foreign key, five deep, as Django's (deprecated there since 6.1, with the same warning: name the relations instead). `prefetch_related` handles reverse relations and forward foreign keys. A prefetched relation answers iteration, `count`, `first` and `exists` from memory. Filtering it further queries the database again.

**N+1 queries are reported.** With DEBUG on, a relation loaded lazily on many objects in one request (five by default, `NPLUSONE_THRESHOLD`; one object's relation used several ways counts once) logs a warning naming it, the line of your code that read it and the fix: `N+1 queries: Article.author was loaded for 23 objects one at a time in one request (from post_list at views.jl:12). Add select_related(:author) to the queryset.` A `select_related`/`prefetch_related` whose objects were never read is reported too. `NPLUSONE = :raise` makes it an error, so a test suite catches regressions; `with_nplusone_allowed() do ... end` covers the deliberate cases, and `NPLUSONE = false` turns it off. `AUTO_PREFETCH = true` goes further: the first time a foreign key is read on one object of a fetched queryset, it's loaded for all of them in one query (django-auto-prefetch's idea; off by default).

**Fetch modes** choose that per queryset (Django 6's `fetch_mode`). `fetch_mode(qs, FETCH_PEERS)` loads a missing foreign key, one-to-one (either way), generic foreign key or deferred field for every object of the queryset at once. `fetch_mode(qs, FETCH_RAISE)` throws `FieldFetchBlocked("Fetching of Book.author blocked.")` instead of querying, so a view can prove it loaded everything it reads. `FETCH_ONE` is the default. Objects reached from those objects (through relations, `select_related`, `prefetch_related` and related managers) get the same mode, and `fetch_mode(obj)` reads it. `raw(qs, sql)` and `create(qs; ...)` keep it too.

More QuerySet tools:

```julia
defer(objects(Post), :body)                  # leave big columns out; reading post.body loads them
only(objects(Post), :title, :author)         # just these fields (and the id)
distinct(values(objects(Post), :status))     # SELECT DISTINCT
distinct(order_by(qs, "author", "-published"), :author)   # DISTINCT ON (PostgreSQL)
latest(objects(Post), :published)            # or Meta(get_latest_by = "published"); earliest() too
in_bulk(objects(Post), [1, 2, 3])            # Dict(id => post)
dates(objects(Post), :published, :month)     # distinct months with posts; datetimes() for hours etc.
raw(Post, "SELECT id, title FROM post WHERE views > ?", [100])   # model instances from your own SQL (run when first used)
raw(Post, "SELECT id, name AS t FROM post"; translations = Dict("t" => "title"))   # columns under other names
complex_filter(objects(Post), Dict("pk" => 1))   # a dict of lookups or a Q, as limit_choices_to
explain(filter(Post; published=true))        # the database's query plan
explain(qs; format = "JSON", analyze = true)  # PostgreSQL's formats and options (ANALYZE, VERBOSE, BUFFERS, ...), MySQL's
query_sql(qs)                                # its SQL with the parameters written in, as Django's str(qs.query)
sql_with_params(qs)                          # (sql, params), to run yourself
```

Saving an object with deferred fields writes only the fields that were loaded.

As in Django, `distinct(qs, fields...)` terms may be annotations or go through registered transforms (`:name__lower`), and it refuses a sliced queryset, `update!`, `aggregate` and an aggregate `annotate`; querysets combined with `|` or `&` must have the same `distinct` ("Cannot combine queries with different distinct fields.").

For many rows at once:

```julia
bulk_create([Post(; title = "p$i") for i in 1:1000]; batch_size = 500)   # ids set on SQLite, PostgreSQL, MariaDB
bulk_create(tags; ignore_conflicts = true)                               # skip duplicates
bulk_create(tags; update_conflicts = true, update_fields = [:count], unique_fields = [:name])
bulk_update(posts, [:views, :title])                                     # a few UPDATE ... CASE statements
for p in iterator(objects(Post); chunk_size = 2000)  ...  end           # one query, read 2000 rows at a time
atomic() do
    acct = first(select_for_update(filter(Account; id = 1)))             # row locked until commit
end
union(filter(Post; featured = true), filter(Post; views__gt = 1000))     # intersection, difference too
```

`iterator` streams one query, as Django's: a server-side cursor on PostgreSQL (`"DISABLE_SERVER_SIDE_CURSORS" => true` in a Dict database setting turns it off, for a transaction pooler), the statement stepped on SQLite, and on MySQL the driver's buffered result made into objects a chunk at a time. Nothing is cached on the queryset. With `prefetch_related` the prefetch runs per chunk, and then `chunk_size` must be given. Outside a transaction, a PostgreSQL iterator holds a pooled connection until its last row is read (or until it's garbage collected, if the loop leaves early). On SQLite, rows written to the table while it's read may or may not show up. On PostgreSQL and MySQL an iterator started in a transaction belongs to it: reading on after the transaction has ended (even if the next one got the same pooled connection) is a `TransactionManagementError`, and leaves that next transaction alone.

`bulk_create` and `bulk_update` don't call `save!` or send signals. Unlike Django, `update!`, `bulk_update` and upserts (`update_conflicts`) stamp `auto_now` fields such as `updated_at`, so "last changed" stays true after bulk writes; pass `touch_auto_now = false` for Django's behaviour. An upsert given two objects with the same `unique_fields` writes the last one (PostgreSQL would refuse the batch). Combined querysets can be ordered, sliced and counted but not filtered further. Querysets of objects combine with querysets of the same model; `values`/`values_list` querysets combine across models when they select the same number of columns (`union(values_list(filter(Result; ...), :assay_id; flat = true), values_list(report.markers, :id; flat = true))`), and the rows take their names from the first. A queryset used as a subquery (`__in`, `Subquery`, `Exists`) drops its ordering unless it's sliced, as in Django, and a `values_list` subquery selects only its named columns.

#### Validation and neighbours

```julia
full_clean(post)                              # raises ValidationError (e.errors: field => messages) if invalid, as Django's
errors = model_errors(post)                   # the same errors as a Dict, without raising; empty when valid
clean_fields(post); validate_unique(post); validate_constraints(post; exclude = [:slug])
full_clean(post; validate_unique = false)

@model struct Bulletin
    slug     = SlugField(unique_for_date = :pub_date)       # also unique_for_month, unique_for_year
    pub_date = DateTimeField()
end

get_next_by(post, :created)                   # also get_previous_by, with filters: get_next_by(post, :created; published = true)
post.get_next_by_created                      # Django's get_next_by_FOO, for non-null date fields
```

- **`full_clean`** raises a `ValidationError` with every error, as Django's (`model_errors` returns them instead). It runs `clean_fields` (each field on its own), then the model's own `Juango.clean`, then `validate_unique` (`unique`, `unique_together`, `unique_for_*`), then `validate_constraints` (`Meta(constraints = ...)`). It skips fields that already have errors, as Django does.
- **`Juango.clean(obj)`** is Django's `Model.clean`, for rules across fields or rows. Throw `ValidationError("message")` for the whole object or `ValidationError(Dict(:field => ["message"]))` for fields. ModelForms call it too (on the instance with the form's data applied), so the admin and the generic edit views apply it. A form's own `clean` function may throw `ValidationError` as well.

  ```julia
  function Juango.clean(b::NumberBlock)
      b.first > b.last && throw(ValidationError("The first number comes after the last."))
  end
  ```
- **Partial saves.** `save!(obj; update_fields = [:status, :approved_at])` writes only those columns, so another request's change to a different field isn't overwritten. `auto_now` fields are written with them (Django leaves them out; `touch_auto_now = false` does too), an empty list saves nothing, and `pre_save`/`post_save` get `update_fields` (a `Set`, or `nothing`). When the row is gone (or `force_update = true` finds none), it's an `ObjectNotUpdated` (alias `NotUpdated`, Django's `Model.NotUpdated`; `e.model` is the object's model), no longer a `DatabaseError`.
- **`get_next_by` and `get_previous_by`** break ties by primary key, and throw `DoesNotExist` at the end.

#### Choices

```julia
@choices Status begin
    DRAFT = "d", "Draft"                         # value, label (gettext_lazy("Draft") translates it)
    PUBLISHED = "p", "Published"
    ARCHIVED = "a"                               # the label comes from the name: "Archived"
end

@model struct Post
    status = CharField(max_length = 1, choices = Status, default = Status.DRAFT)
    medium = CharField(max_length = 10, blank = true,
                       choices = ["Audio" => ["vinyl" => "Vinyl", "cd" => "CD"], "Video" => ["vhs" => "VHS"]])
    shelf  = CharField(max_length = 10, choices = () -> [s.code => s.name for s in shelves()])   # read when needed
end

filter(Post; status = Status.PUBLISHED)
post.status == Status.DRAFT                     # members equal their values
post.get_status_display                         # "Draft" (also get_display(post, :status), and in templates)
Status.choices; Status.values; Status.label("p")
```

- **Members** are `Choice`s with `.value`, `.label` and `.name`. They equal and hash like their values, so they work as query values and Dict keys. Loading from the database gives back the plain value, as in Django.
- **Grouped choices** become optgroups in forms.
- **A function** as `choices` is called each time the choices are needed, both for validation and for forms (Django 5's callable choices).

#### Natural keys and legacy columns: to_field and db_column

```julia
plate  = ForeignKey(Plate; on_delete = :CASCADE, to_field = :barcode)   # stores the plate's barcode, not its id
count_ = IntegerField(db_column = "count")                              # a column named other than the field
```

`to_field` names a unique field of the related model. The column takes that field's type, and the database constraint refers to it. `filter(Well; plate = "P-0001")` compares barcodes, `well.plate_id` is the barcode, and joins, `select_related`, `prefetch_related`, cascades and forms follow the field. `db_column` changes only the column's name: lookups, `values()` keys and serializers still use the field's name.

#### What deleting does: on_delete

```julia
record = ForeignKey(Record, on_delete = :RESTRICT)              # see below
venue  = ForeignKey(Venue, on_delete = :SET_DEFAULT, default = default_venue_id)
backup = ForeignKey(Venue, on_delete = SET(fallback), null = true)   # an object, a key, or a function returning one
```

- **The options.** `:CASCADE` deletes the referencing rows too, `:SET_NULL` clears the key (it needs `null = true`), `:PROTECT` refuses with `ProtectedError`, and `:DO_NOTHING` leaves the rows alone. `:SET_DEFAULT` points the key at its `default`, and `SET(x)` points it at `x` or at what `x()` returns.
- **Carried out by the database** (Django 6's `DB_CASCADE`, `DB_SET_NULL`, `DB_SET_DEFAULT`). With `:DB_CASCADE`, `:DB_SET_NULL` or `:DB_SET_DEFAULT`, the foreign key constraint gets `ON DELETE CASCADE`, `SET NULL` or `SET DEFAULT`. Juango's delete leaves those rows to the database: it deletes the target in one statement, sends no signals for the rows the database changes, and doesn't count them. Rows deleted with raw SQL or by another program are handled the same way. `:DB_SET_NULL` needs `null = true`, and `:DB_SET_DEFAULT` needs a `db_default`; MySQL and MariaDB can't do `:DB_SET_DEFAULT`. Switching between a Juango-side and a database-side option is a migration that alters the constraint.
- **`:RESTRICT`** works like `:PROTECT`, with one exception, as in Django. Deleting is allowed when the rows pointing through the key are deleted by the same operation. For example, deleting a band deletes its records and its tracks together, even though a track's `record` key is restricted. Deleting just the record raises `RestrictedError`.
- **Telling users.** The errors carry the rows that block the delete (`e.protected_objects`, `e.restricted_objects`, as Django's), and `protected_message(e)` makes a sentence of them, with plurals that agree: `Can't delete this author: 2 articles still refer to it (“A”, “B”).` The admin shows it.
- **The admin's delete page** lists everything the delete takes along, nested under what it hangs from, as Django's; protected rows, and kinds the user may not delete, make it a "Cannot delete" page.
- **The database checks the keys too**, on every backend: a row can't point at a row that isn't there. On SQLite (since #260, as Django) the keys are checked when the transaction commits, so rows that refer to each other can be written in any order within one; a key with `:DO_NOTHING` that's left pointing at a deleted row fails the commit. SQLite databases from before #260 should be checked for such orphans first: `PRAGMA foreign_key_check` lists them.

#### Integer sizes and primary keys

```julia
@model struct Stats
    visits = PositiveBigIntegerField(default = 0)   # also BigIntegerField, SmallIntegerField,
    rank   = SmallIntegerField(null = true)         # PositiveIntegerField, PositiveSmallIntegerField
end

configure!(DEFAULT_AUTO_FIELD = :BigAutoField)      # the automatic `id`: :BigAutoField (default), :AutoField, :SmallAutoField
const APP = App("shop"; default_auto_field = :AutoField)     # per app
@model struct Tag
    name = CharField(max_length = 20)
    Meta(pk = SmallAutoField())                    # per model
end
```

- **Sizes.** `IntegerField` is a 32-bit `INTEGER`, as in Django. The other integer fields are `BIGINT` and `SMALLINT`, and `full_clean` and forms check their ranges.
- **Positive fields.** They get `CHECK (col >= 0)` on Postgres and SQLite, and `UNSIGNED` columns on MySQL/MariaDB.
- **Primary keys and foreign keys.** Foreign keys use the size of the key they point at.
- **Changing the key size.** Changing `DEFAULT_AUTO_FIELD`, an app's `default_auto_field` or `Meta(pk = ...)` makes `makemigrations` write an `AlterPrimaryKey`. It changes the key and the foreign keys pointing at it; on MySQL it drops and re-adds those foreign keys.
- **Changing to or from a composite key.** Switching a model between the automatic id and a `CompositePrimaryKey` (or a key field of its own), or between composite keys, writes an `AlterPrimaryKey(table, :composite; pk_columns = [...])` after the new columns are added. On SQLite the table is rebuilt; elsewhere the old key is dropped and the new one added. The rows are kept, and a new automatic id numbers them afresh. If other tables have foreign keys pointing at the key, the migration refuses to run, where Django moves those keys too: remove them first and add them back afterwards. Changing to or from a UUID key isn't supported.
- **Juango's own apps** always use 64-bit keys.

#### Decimals

```julia
@model struct Product
    name  = CharField(max_length = 100)
    price = DecimalField(max_digits = 10, decimal_places = 2)    # NUMERIC(10, 2)
end

p = create(Product; name = "Tea", price = dec"4.95")    # dec"..." or Decimal("4.95"); integers and floats convert
p.price * 3                                              # dec"14.85", exact
aggregate(objects(Product); total = Sum(:price))[:total] # a Decimal, without binary rounding errors
round(dec"2.675"; digits = 2)                            # dec"2.68" (half to even; RoundNearestTiesAway rounds half up)
```

`max_digits` and `decimal_places` go together: give both, or leave both out for a plain `NUMERIC` of any precision (Django 6.1's `DecimalField()`, on PostgreSQL and SQLite; SQLite keeps 15 significant digits). MySQL has no such column, so there `manage.jl check` reports `fields.E130` and `fields.E132`, and `migrate` refuses it.

- **The `Decimal` type.** `Decimal` is an exact decimal number, like Python's `decimal.Decimal`. Juango includes its own, because the Decimals package is too limited (no hashing, inexact division). `+`, `-` and `*` are exact, and `/` gives 28 significant digits. A Decimal keeps its scale: `dec"1.50"` prints as `1.50` and equals `dec"1.5"`. `round(d; digits)` rounds to exactly that many places and pads with zeros. Floats convert through their shortest form, so `Decimal(0.1) == dec"0.1"`.
- **Saving and loading.** Values are rounded to `decimal_places` when they are saved and loaded. `full_clean` and forms check `max_digits` and `decimal_places` with Django's messages. The form widget is a number input with `step="0.01"`.
- **Databases.** Postgres uses `NUMERIC(p, s)` and MySQL/MariaDB `DECIMAL(p, s)`, both exact. SQLite has no exact decimal type. Its `NUMERIC` column stores values as doubles (about 15 significant digits), which is enough for amounts of money. `Sum`, `Min`, `Max` and arithmetic on decimal fields return Decimals. Other computed numbers (`Avg` of an integer field, for example) are `Float64` as before.
- **Output.** Fixtures store decimals as strings (`"4.95"`), as Django does. Templates print them exactly, including `floatformat`, `localize` and `intcomma`. `JsonResponse` writes them as JSON numbers.

#### Dates and times in queries

```julia
filter(Post; created__year = 2026, created__hour__gte = 9)          # transforms chain into lookups
filter(Post; created__date = Date(2026, 3, 1), created__week_day = 2)
filter(Post; created__quarter = 1, created__iso_year = 2026, created__time__lt = Dates.Time(12))
annotate(Post; q = ExtractQuarter(:created), month = TruncMonth(:created))
annotate(values(annotate(Post; month = TruncMonth(:created)), :month); n = Count(:id))   # posts per month
```

- **Transforms:** `year`, `quarter`, `month`, `week` (ISO), `week_day` (1 = Sunday, as Django), `iso_week_day` (1 = Monday), `iso_year`, `day`, `hour`, `minute`, `second`, `date` and `time`. They work on date, datetime and time fields, and chain into any lookup (`created__month__in = [6, 7]`).
- **Functions:** `Extract(x, part)` and `ExtractYear` … `ExtractSecond` give integers. `Trunc(x, kind)` and `TruncYear`, `TruncQuarter`, `TruncMonth`, `TruncWeek`, `TruncDay`, `TruncHour`, `TruncMinute`, `TruncSecond` give datetimes (or dates for a date field). `TruncDate` and `TruncTime` give the date or time of a datetime. All of them take `tzinfo =` (a `TimeZone`, or a zone's name), the zone a datetime is taken in instead of the current one (with USE_TZ), and the `Trunc`s take `output_field =` (`DateField()`, `TimeField()` or `DateTimeField()`): `Trunc(:created, :day; output_field = DateField(), tzinfo = "Australia/Melbourne")` is the date there. As in Django, a date field can't be truncated to a datetime or by the hour, nor a time field by the day or more. `datetimes(qs, :created, :day; tzinfo = ...)` truncates in that zone too.
- **Time zones.** With `USE_TZ`, datetimes are converted to the current time zone first, as in Django: Postgres uses `AT TIME ZONE`, and SQLite uses two functions Juango registers on its connections. MySQL/MariaDB uses `CONVERT_TZ`, which needs the server's time zone tables (`mysql_tzinfo_to_sql`); without them, only `TIME_ZONE = "UTC"` works there.

#### Times of day and durations

```julia
@model struct Shift
    starts = TimeField()                       # Dates.Time; auto_now / auto_now_add work too
    length = DurationField()                   # Hour(8) + Minute(30), read back as a CompoundPeriod
    opened = DateTimeField()
end

filter(Shift; starts__gte = Dates.Time(9), length__lt = Hour(1))
annotate(Shift; ends = F(:opened) + F(:length))                   # a datetime
filter(Shift; opened__gt = Value(now()) - F(:length))              # datetimes minus durations
annotate(Shift; took = F(:closed) - F(:opened))                    # datetime - datetime: a duration
aggregate(objects(Shift); total = Sum(:length))
```

- **Durations** are fixed `Period`s or `CompoundPeriod`s, and come back as a canonical `CompoundPeriod` (`Day(1) + Hour(2)`). Months and years have no fixed length, so a duration can't hold them, as Python's `timedelta` can't.
- **Storage.** Postgres stores `TIME` and `INTERVAL` and does the arithmetic natively. MySQL/MariaDB use `TIME(6)`, SQLite stores times as text, and both store durations as a number of microseconds. `datetime ± duration` and `datetime - datetime` get the right SQL on each database.
- **Text forms.** Templates and forms show durations as Django does (`1 day, 2:03:00`), and form inputs accept that, `1 02:03:00`, a number of seconds, or ISO 8601 (`P1DT2H`). Fixtures write times as `06:30:00` and durations as `1 02:03:00`.

#### Binary data, IP addresses and file paths

```julia
@model struct Device
    ip     = GenericIPAddressField(null = true, blank = true)   # protocol = "IPv4" / "IPv6", unpack_ipv4 = true
    key    = BinaryField(max_length = 32)                       # Vector{UInt8}
    script = FilePathField(path = "/srv/scripts", match = r"\.sh$", recursive = true)
end
```

- **`GenericIPAddressField`** stores addresses in their normal form (`2001:DB8::0:1` becomes `2001:db8::1`) and rejects invalid ones with Django's messages. Postgres uses `INET`, the other databases `CHAR(39)`. A blank value is stored as NULL, so `blank = true` needs `null = true`.
- **`BinaryField`** holds raw bytes: `BYTEA`, `LONGBLOB` or `BLOB`. It isn't editable in forms, and fixtures carry it as base64.
- **`FilePathField`** stores a path. Forms offer the matching files (or folders, with `allow_folders = true`) under `path` as a select, and refuse any other value.

#### The other side of a foreign key

`author.posts` (the `related_name`, or `post_set`) is a queryset of the author's posts, and changes the relation as Django's related manager does:

```julia
create(author.posts; title = "Hello")       # a Post whose author is `author`
add!(author.posts, p1, p2)                  # point their author at `author` (one UPDATE; bulk = false saves each)
set!(author.posts, [p1])                    # with a nullable key the others are set to NULL; without one they stay
remove!(author.posts, p2); clear!(author.posts)    # a nullable key only (else delete them, or give them another author)
```

After `prefetch_related(objects(Author), :posts)`, a change through `author.posts` drops the prefetched rows, so the next access sees it. An unsaved object's reverse relation has no rows. An object assigned to a foreign key must be of the related model (or a proxy, parent or child of it), and one that is still unsaved when its owner is saved stops the save, as in Django; saved by then, its key is taken at that moment.

#### Many-to-many

```julia
@model struct Post
    title = CharField(max_length=200)
    tags  = ManyToManyField(Tag; related_name=:posts, blank=true)
end

add!(post.tags, julia, web)      # objects or ids; existing links are skipped
create(post.tags; name = "new")  # a Tag, added to the post's tags
remove!(post.tags, web)
set!(post.tags, [julia, db])     # only the differences are written; clear = true removes all first
clear!(post.tags)
post.tags                        # QuerySet{Tag};   tag.posts is QuerySet{Post}
filter(Post; tags__name="julia")                  # lookups in both directions
prefetch_related(objects(Post), :tags)            # 1 extra query for any number of posts
```

- **What can be added.** Objects of the related model (or their keys, or with a `to_field` through model that field's value, `add!(article.authors, "jean")`); an object of another model or a key that isn't one is refused, as in Django. `post.tags = [...]` is an error: use `set!`. A change drops the relation's prefetched rows.
- **Reverse names.** The reverse side is `tag.post_set` (or `related_name`) on an object, and `post` in lookups (`filter(Tag; post__title = "x")`, `Count(:post)`), or `related_query_name` when given; the same holds for foreign keys. A many-to-many to `USER_MODEL` names its join column `user_id`.
- **Join table.** Juango creates a join table (`post_tags`, unique per pair) that migrations manage like any other table. Deleting either side removes its links. `through(Post, :tags)` is its model (Django's `Post.tags.through`), with foreign keys `post` and `tag` (`from_post`/`to_post` for a relation to the same model): query it, `bulk_create` links, or connect `m2m_changed` with it as the sender.
- **Custom intermediate model.** Use `through=:Membership` for one with extra fields, and fill those fields with `add!(club.members, ann; through_defaults=Dict(:role => "chair"))` (a function as a default is called once per call; `create`, `set!`, `get_or_create` and `update_or_create` through the relation take `through_defaults` too). One with two foreign keys to the same model (an invitation's inviter and invitee) needs `through_fields = (:event, :invitee)`, its keys to this model and the related one; without it Juango refuses the relation, as Django does.
- **Self-referential relations.** `friends = ManyToManyField(:self)` is symmetrical: adding Bob to Ann's friends adds Ann to Bob's, and removing works both ways. Use `symmetrical = false` for one-way relations such as "follows".
- **Forms and admin.** `ModelForm` renders a multiple select and `save!(form)` saves the relation. After `save!(form; commit=false)`, call `save_m2m!(form)` once the object is saved. The admin does this for you.
- **`unique_together`.** `Meta(unique_together=[(:code, :batch)])` adds a multi-column unique constraint, and migrations track it (`AlterUniqueTogether`).

#### Expressions, annotations and aggregation

```julia
update!(filter(Post; id=1); views = F(:views) + 1)              # atomic increment, no race
post.views = F(:views) + 1; save!(post)                         # the same on one object (then post.views is the new number)
filter(Post; updated__gt = F(:created))                         # compare columns
annotate(objects(Author); n = Count(:posts)) |> filter(n__gt = 2) |> order_by("-n")   # GROUP BY / HAVING
annotate(objects(Author); published = Count(:posts; filter = Q(posts__published = true)))
values(objects(Post), :status) |> annotate(n = Count())        # rows like Dict(:status => "p", :n => 12)
aggregate(objects(Post); total = Sum(:views), avg = Avg(:views))   # Dict(:total => ..., :avg => ...)
aggregate(objects(Post), Avg(:views))                           # Dict(:views__avg => ...), Django's default name
annotate(objects(Post); popular = Q(views__gt = 100))           # a condition as a true/false column
values_list(objects(Post), :title, :author__name)               # tuples; flat=true for one field, named=true for NamedTuples
filter(Plate; id__in = values_list(filter(Event; kind = "load"), :plate_id; flat = true))   # one query: a subquery
```

`lookup_value(post, "author__profile__city")` follows the same kind of path on an object: `nothing` (or `default`) where a relation is empty, and a property that throws is logged rather than raised.

With DEBUG on, paginating an unordered queryset, or slicing one from a later row, logs a warning once: without `order_by` or `Meta(ordering)` the database may return rows in any order, so pages overlap or skip rows (`first` and `last` already order by the primary key).

`values` and `values_list` return lazy QuerySets, as in Django: they chain (`order_by`, `distinct`, slices, `count`, `exists`), `first` and `last` give `nothing` when there are no rows, and nothing runs until they're iterated, compared with a vector or `collect`ed. Collect one when you need a snapshot that later writes can't change. A few vector idioms need `collect` too: `[qs1; qs2]` is a vector of two querysets, not their rows (using it as a query value is an error naming this), `filter(pred, qs)` is the ORM's `filter`, and `findfirst` needs a vector.

- **Aggregates:** `Count`, `Sum`, `Avg`, `Min`, `Max`, with `distinct=` and `filter=`.
- **Functions:** `Lower`, `Upper`, `Length`, `Coalesce`, `Concat`, `Cast(x, :float)`, `Now()`, and `ExtractYear`/`ExtractMonth`/`ExtractDay`.
- **Conditionals:** `Case(When(; views__gte=100, then="hot"); default="cold")`.
- **Arguments:** strings and symbols inside functions are field names, and they can follow relations (`:author__name`). Wrap literals in `Value("...")`.
- **Subqueries:**
  - `annotate(objects(Author); latest = Subquery(values(order_by(filter(Post; author=OuterRef(:id)), "-created"), :title)[1:1]))`
  - `filter(objects(Author), Exists(filter(Post; author=OuterRef(:id))))`, negated with `!Exists(...)`
  - Conditions combine whatever they are: `Q(genre = "poetry") & !Exists(...)`, `Q(rating__gt = 4) | Exists(...)`, `xor(...)`, and `When(Exists(...); then = ...)`.
- **Lookups as expressions:** `Exact`, `IExact`, `GreaterThan`, `GreaterThanOrEqual`, `LessThan`, `LessThanOrEqual`, `In`, `Range`, `IsNull`, `Contains`, `StartsWith`, `EndsWith` (and `I...` forms), in `annotate`, `filter`, `order_by` and `When`: `annotate(qs; modern = GreaterThan(F(:year), 1900))`, `filter(qs, Exact(F(:year), 1942) | GreaterThan(F(:year), 2000))`.
- **Operators:** `F(:x) + 1`, `-`, `*`, `/`, `%` (MOD), `^` (POWER), and on integers `&`, `|`, `⊻`, `<<`, `>>`. `~F(:flag)` negates a boolean. `F(:name)[1:3]` and `OuterRef(:code)[1]` are substrings.
- **`alias(qs; n = Count(:books))`:** a name for `filter`, `order_by` and `annotate` to use, without selecting it.
- **`RawSQL("num_employees > ?", [100]; output = :bool)`:** an SQL fragment as an expression, with parameters (never put user input in the SQL itself). `ExpressionWrapper(expr; output_field = DurationField())` (or `output = :duration`) gives an expression a type, so its values convert.
- **`output_field`:** `Value`, the aggregates, `Coalesce`, `Greatest`, `Least`, `NullIf`, `Subquery`, `Window`, `Case`, `RawSQL` and `ExpressionWrapper` take Django's `output_field` (a field, or a kind such as `:int`): their values are that field's (`Avg(:rating; output_field = DecimalField())` gives Decimals, `Value(1; output_field = BooleanField())` true), through a custom field's `from_db_value` too.
- **Functions of your own:** `Func(args...; func, template = "%(function)s(%(expressions)s)", arg_joiner = ", ", arity, output_field, placeholders...)` is Django's `Func`. `MyLower(x) = Func(x; func = "LOWER")`; `Func(:name; func = "POSITION", template = "%(function)s('%(substring)s' IN %(expressions)s)", substring = "x", output_field = IntegerField())`. `as_sqlite`, `as_postgresql` and `as_mysql` (MariaDB too), or `as_<vendor>` of another backend (its `lowercase(vendor(b))`), change it on one database: a NamedTuple (`as_mysql = (func = "CONCAT_WS", template = "%(function)s('', %(expressions)s)")`), or a function `(sqls, params) -> sql` given the arguments' SQL. `arity` checks the number of arguments; `%%` is a `%`. Never put user input in `func`, `template` or the placeholders.
- **Aggregates of your own:** `Aggregate(args...; func, template = "%(function)s(%(distinct)s%(expressions)s%(order_by)s)%(filter)s", name, distinct, allow_distinct, filter, default, order_by, allow_order_by, arity, output_field, as_<vendor>...)` is Django's `Aggregate`: `MySum(x; kw...) = Aggregate(x; func = "SUM", name = "MySum", allow_distinct = true, kw...)` works in `aggregate`, `annotate` (grouping as the built-in ones) and `Window`, and `aggregate(qs, MySum(:pages))` names it `:pages__mysum`. `distinct = true` needs `allow_distinct`, `order_by` (`%(order_by)s` in the template) `allow_order_by`, as Django's. `filter = Q(...)` is `%(filter)s`, a `FILTER (WHERE ...)` clause on PostgreSQL and SQLite; on MySQL/MariaDB (or with a template without `%(filter)s`) the first argument is NULL for the other rows (`CASE WHEN`), as Django's. Without an `output_field`, `Coalesce`, `Greatest`, `Least` and `NullIf` take their first typed argument's (a field, a decimal field's values as `Decimal`s, a `Value` or `ExpressionWrapper` with an `output_field`, a `Cast`).
- **`aggregate` over annotations:** `aggregate(annotate(qs; n = Count(:authors)); avg = Avg(:n))` runs the annotated query as a subquery.
- **Window functions:** `annotate(qs; rank = Window(RowNumber(); partition_by=[:author], order_by=["-views"]))`, also with `Rank`, `DenseRank`, `Lag`, `Lead`, `FirstValue`, `LastValue`, `NthValue`, `Ntile`, `PercentRank`, `CumeDist` and aggregates over a window. A frame narrows the window: `Window(Sum(:amount); order_by = ["day"], frame = RowRange(start = -6, stop = 0))` is a seven-row moving sum, `RowRange(stop = 0)` a running total, and `ValueRange(...)` counts in the ordering's values (`RANGE`). `exclusion = :current_row` (or `:group`, `:ties`) works on PostgreSQL and SQLite. You can order and filter by them: `filter(qs; rank = 1)` wraps the query, because SQL can't filter on a window function directly. Plain conditions in the same queryset apply before the window is computed, as in Django.
- **`FilteredRelation`:** join a relation with an extra condition in the JOIN's `ON` clause, so authors without a match are kept and aggregates see only matching rows. It works with forward and reverse relations, one level deep:
  - `qs = annotate(Author; pub = FilteredRelation(:posts; condition = Q(posts__published = true)))`
  - `annotate(qs; n = Count(:pub))`, `filter(qs; pub__title__contains = "Julia")`, `exclude(qs; pub__views = 0)`, `order_by(qs, "pub__views")`
- **`values()` is lazy.** It returns a queryset whose rows are `Dict`s. Aggregates in `annotate` after `values(:field)` group by that field, and a later `values(...)` only picks the columns. As in Django, a row has the fields `values()` names, and the annotations made after it (an annotation made before it is there only if it's named). As in Django, combining aggregates over two different reverse relations multiplies rows, so use `distinct=true`.

**More functions** live in `Juango.Functions` (Django's `django.db.models.functions`):

```julia
using Juango.Functions
annotate(Product; slug = Lower(Replace(:name, " ", "-")), code = LPad(Cast(:id, :string), 6, "0"),
         cheapest = Least(:price, :sale_price), net = Round(F(:price) / 1.2, 2), h = SHA256(:name))
aggregate(Product; sd = StdDev(:price), names = StringAgg(:name, ", "; ordering = "name"),
          ids = ArrayAgg(:id; ordering = "-id"), total = Sum(:price; default = 0))
filter(Product; name__regex = "^[A-Z]{2}-\\d+", code__iregex = "x\$")
```

- **Comparison and text:** `Greatest`, `Least`, `NullIf`, `Collate`, `Replace`, `Substr`, `Left`, `Right`, `Trim`, `LTrim`, `RTrim`, `LPad`, `RPad`, `Repeat`, `Reverse`, `StrIndex`, `MD5`, `SHA256`, `Chr` and `Ord`.
- **Math:** `Abs`, `Round`, `Ceil`, `Floor`, `Mod`, `Power`, `Sqrt`, `Sign`, `Ln`, `Log`, `Exp`, the trigonometric functions, `Degrees`, `Radians` and `Pi`.
- **Aggregates:** `StdDev` and `Variance` (`sample = true`), `StringAgg`, `ArrayAgg` (also `JSONBAgg`), `BoolAnd`, `BoolOr`, `BitAnd`, `BitOr` and `AnyValue` (SQL's `ANY_VALUE`: one of the group's values; not on MariaDB). Every aggregate takes `filter =` and `default =`.
- **JSON and UUIDs:** `JSONArray(exprs...)` builds a JSON array per row (`JSONObject(; key = expr...)` an object; they nest). `UUID4()` and `UUID7()` make a UUID per row in the database (`update!(qs; uuid = UUID4())`, `create(M; uuid = UUID4())`): PostgreSQL (`UUID7` from version 18, with an optional `shift` interval there), SQLite and MariaDB 11.7+; not MySQL. `ArraySubquery(values(qs, :field))` (PostgreSQL) is a subquery's values as a `Vector`. `JSONNull()` is JSON's `null` in a JSONField, apart from SQL NULL (`nothing`): `create(Dog; data = JSONNull())`, `filter(Dog; data = JSONNull())`, `data__key = JSONNull()`; `data = nothing` and `data__isnull = true` find SQL NULL.
- **How they work on each database.** `ArrayAgg` builds a JSON array in the database, so it works everywhere, and dates come back as text. MySQL ignores the ordering of `ArrayAgg`; MariaDB respects it. `Greatest`/`Least` follow each database's NULL rules. SQLite lacks many of these functions, so Juango registers Julia versions on its connections.
- **Regular expressions.** `regex` and `iregex` lookups use the database's own syntax: `~` and `~*` on Postgres, PCRE or ICU on MySQL, and Julia's PCRE on SQLite.

#### Async

Views already run as tasks on a thread pool, so blocking database calls don't hold up the server. For starting work and collecting it later, or running queries side by side, Juango has Django's async names. Each returns a `Task`:

```julia
t1, t2 = acount(Post), afirst(filter(Comment; approved = false))
n, c = fetch(t1), fetch(t2)
post = fetch(acreate(Post; title = "x"))
for p in aiterator(objects(Post)) ... end            # rows fetched by a background task
```

There are `aget`, `acreate`, `acount`, `aexists`, `afirst`, `alast`, `acollect`, `aget_or_create`, `aupdate_or_create`, `abulk_create`, `abulk_update`, `aaggregate`, `ain_bulk`, `alatest`, `aearliest`, `acontains`, `aexplain`, `aprefetch_related_objects`, `aupdate!`, `adelete!`, `asave!`, `arefresh!` and `aauthenticate`, the related managers' `aadd!`, `aremove!`, `aclear!` and `aset!` (`acreate`, `aget_or_create` and `aupdate_or_create` take a related manager too: `fetch(aadd!(post.tags, t))`), plus `run_async(f)` and `sync_to_async(f)` for your own functions. The task runs with the caller's database alias, language and time zone. Inside `atomic()` the work runs at once in the calling task instead, so it's part of the transaction. A view may return a `Task`, and the handler waits for it.

#### GIS: JuangoGIS

GeoDjango's port (geometry and raster fields on PostGIS, spatial lookups, distances, GeoJSON, KML, shapefiles, LayerMapping, GeoIP2) is a separate package, **JuangoGIS**, in [`lib/JuangoGIS`](lib/JuangoGIS/README.md):

```julia
using Juango, JuangoGIS
@model struct City
    name     = CharField(max_length = 100)
    location = PointField()
end
filter(City; location__distance_lte = (Point(174.78, -41.29), D(km = 50)))
```

#### Managers

```julia
Juango.default_queryset(::Type{Post}) = filter(base_objects(Post); deleted = false)   # hide soft-deleted rows
Juango.manager(::Type{Post}, ::Val{:published}) = filter(Post; status = "p")          # objects(Post, :published)
published(qs::QuerySet{Post}) = filter(qs; status = "p")                              # chainable method:
objects(Post) |> published |> order_by("-created")
```

- **`default_queryset`** is what `objects`, `filter(Model; ...)`, reverse relations and the admin see. Build it on `base_objects(Model)`, never on `objects(Model)`, which would recurse.
- **`base_objects`** is the unfiltered table. Foreign-key access, cascading deletes and uniqueness checks always use it, like Django's base manager.
- **Admin:** `Admin.register!(Post; queryset = req -> ...)` sets what the admin lists and edits.

`CharField(db_collation = "C")` (or `TextField`) gives the column a collation, for a case- or accent-insensitive column, or byte order: `"C"` or an ICU collation such as `"und-x-icu"` on PostgreSQL, `"utf8mb4_bin"` on MySQL, `"NOCASE"` on SQLite. Changing it is a migration (`AlterField`).

`Meta(order_with_respect_to = :question)` keeps each question's answers in an order of their own, as Django's: a hidden `_order` column (a migration adds it), new answers go last (one past the highest `_order`; `bulk_create` numbers its objects per question and keeps an `_order` given by hand), `get_order(question, Answer)` gives their ids in order, `set_order!(question, Answer, ids)` reorders them in one UPDATE (ids of other questions' answers are ignored), and `get_next_in_order(answer)` / `get_previous_in_order(answer)` step through them. It's the default ordering unless `Meta(ordering)` says otherwise.

`Meta(default_related_name = "%(class)s_items")` names the reverse side of a model's relations that don't set `related_name` (and their query name), as Django's.

#### Custom fields

A field type of your own is a function returning a built-in field with Django's Field API methods as keywords (each a function, all optional):

```julia
struct Team
    title::String
end
TeamField(; kw...) = CharField(; max_length = 100,
    from_db_value = v -> v === nothing ? nothing : Team(v),          # a database value as yours
    get_prep_value = v -> v isa Team ? v.title : v,                  # yours as a query or save value
    to_python = v -> v isa Team ? v : Team(string(v)),               # full_clean and deserialization; throw ValidationError to refuse
    value_to_string = obj -> obj.team.title,                         # what the serializers write
    pre_save = (obj, add) -> obj.team,                               # the value to save (add: a new row), kept on the object
    formfield = f -> CharField(max_length = 100),                    # its ModelForm field (`f` the default), or nothing for none
    kw...)
```

- **`from_db_value(v)`** converts each value read: rows, `values`, `values_list`, aggregates such as `Max` of the field, and keys returned by an INSERT (an `AutoField` of your own).
- **`get_prep_value(v)`** converts each value written or compared (`filter(Player; team = Team("x"))`), before the kind's own conversion; **`get_db_prep_value(v, vendor)`** replaces both, with the vendor (`"sqlite"`, `"postgresql"`, `"mysql"`), and **`get_db_prep_save(v, vendor)`** does that for writes only (save, `bulk_create`, `bulk_update`, `update!`).
- **`pre_save(obj, add)`** runs in `save!` and `bulk_create`, for the fields being saved (not for a fixture's raw save), as `auto_now` does: a key field can make its own value (Django's custom primary key).
- **`to_python(v)`** runs in `full_clean` (its value replaces the object's) and when deserializing; **`value_to_string(obj)`** is what `serialize` writes for a value that isn't `nothing`.
- **`formfield(f)`** gets the form field a `ModelForm` would use and returns it (changed or not), another one (which takes the model field's name, and its label, help text and whether it's required), or `nothing` to leave the field off.
- **`db_type = "VARCHAR(20)"`** (or a Dict of vendor => type) is the column's SQL type; **`rel_db_type`** (the same) is the column type of a foreign key pointing at the field (Django's `rel_db_type`; without one, a foreign key takes the field's `db_type`).
- **`value_from_object(obj)`** is the field's value for `model_to_dict` (a form's initial data) and the serializers (`Juango.value_from_object(f, obj)` calls it).
- `Juango.deconstruct(f)` gives `(name, path, args, kwargs)`, as Django's `Field.deconstruct()`: the field's name (`nothing` before it's on a model), its constructor (`"Juango.CharField"`), no positional arguments, and the keyword arguments that differ from the constructor's defaults (a relation's `to` and `on_delete` always), which make an equal field again.
- `get_internal_type(f)` gives Django's class name of a field (`"CharField"`, `"ForeignKey"`, `"BigAutoField"`, ...). A foreign key to a key field of your own is serialized as its text (its `string`), and read back through that field's `to_python`, as Django's.
- **`descriptor_class = D`** gives the field's attribute a descriptor of its own (Django's `Field.descriptor_class`): each model the field is on gets `D(field)`, a `Juango.FieldDescriptor`, and `obj.name` calls `Juango.descriptor_get(d, obj)`, `obj.name = v` `Juango.descriptor_set!(d, obj, v)`. The set also runs for the constructor's value (or the default) and for each value of a row read from the database, as Django's `__init__`; the get for `{{ obj.name }}` and `value_from_object` (forms' initial data, the serializers). Inside them, `Juango.instance_value(obj, d.field)` is the stored value (a deferred field loaded first: Django's `DeferredAttribute.__get__`) and `Juango.set_instance_value!(obj, d.field, v)` stores one as it is (`instance.__dict__[attname] = v`); a method left out does what Juango does without a descriptor. As Django's, `save!`, `bulk_create` and `bulk_update` write what the get gives (`Field.pre_save`'s `getattr`, a primary key field's too, as `_get_pk_val`: the row's key is the get's value; the object keeps its stored value), `refresh!` and loading a deferred field set each reloaded value through the set (from the reloaded copy's get: Django's `setattr(obj, attname, getattr(db_instance, attname))`), and `obj.pk` and `obj.pk = v` go through the primary key field's descriptor; queries use the stored value. As Django's, the descriptor is on the attribute name: a `ForeignKey`'s is on `obj.author_id` (assigning `obj.author` sets it too). `Juango.field_descriptor(Model, :name)` gives a model's descriptor (Django's `Model.name`), a `Juango.DeferredAttribute` for a field without one. A model with no such field pays nothing for it on attribute reads.

      struct Counting <: Juango.FieldDescriptor
          field::Juango.Field
      end
      Juango.descriptor_get(d::Counting, obj) = (count_read!(obj); Juango.instance_value(obj, d.field))
      CountedField(; kw...) = CharField(; descriptor_class = Counting, kw...)
- Not translated: `deconstruct` (Juango's migrations record the column a field makes, which includes its `db_type`, not the field's constructor call).

#### Model inheritance

```julia
@abstract_model struct TimeStamped            # no table; fields and Meta are inherited
    created = DateTimeField(auto_now_add = true)
    Meta(ordering = ["-created"])
end
@model struct Post <: TimeStamped
    title = CharField(max_length = 200)
end

@model struct Place                           # multi-table: each subclass adds a table
    name = CharField(max_length = 50)
end
@model struct Restaurant <: Place             # id is also a foreign key to place.id
    serves_pizza = BooleanField()
end
filter(Restaurant; name = "Napoli")           # parent fields work everywhere (JOIN)
place.restaurant; restaurant.place_ptr        # the other part of the same row, or nothing

@model struct BigPlace <: Place               # proxy: same table, own type, manager and admin
    Meta(proxy = true, ordering = ["-name"])
end

@model struct Profile
    user = OneToOneField(User)                # user.profile is an object (or nothing)
end
```

- **Abstract models** can extend each other, and a model (or abstract model) can take several: `@model struct Note <: TimeStamped ... Meta(mixins = [SoftDeletable]) end`, or `Meta(mixins = [TimeStamped, SoftDeletable])` without a supertype (Django's `class Note(TimeStamped, SoftDeletable)`). As in Django, the first base that has a field gives it (each base resolved through its own bases first), the model's own fields replace inherited ones, and each `Meta` option comes from the first base that sets it (Django takes the first base's whole `Meta`). A model is a Julia subtype of its supertype only, so methods written for a mixin's type don't apply to it.
- **Multi-table children:** saving writes every table in one transaction, deleting a child removes its parent row too, and `update!` splits across the tables. Reverse relations and lookups of the parent work from the child.
- **Migrations** create child tables with `parent = "place"`.
- **Trees** (django-treebeard's materialized paths). A model `<: MPNode` gets `path`, `depth` and `numchild`, and `objects(Category)` is ordered by path (as treebeard's manager: an ordering of the queryset's own, so it holds in queries with aggregates, and `order_by` replaces it; a multi-table child's objects too), so each part of a tree is one query:
  - **Building:** `add_root!(Category; name = "Food")`, `add_child!(food; name = "Fruit")` and `add_sibling!(fruit, "left"; ...)`.
  - **Reading:** `get_children`, `get_children_count`, `get_descendants(node; include_self, max_depth)`, `get_descendant_count`, `get_ancestors`, `get_siblings`, `get_parent` and `get_root`. `get_tree(Category, parent; max_depth)` returns the whole tree (or a branch) depth-first, and `tree_label(node)` indents a node's name for lists. `get_annotated_list(Category, parent; max_depth)` (or `get_annotated_list_qs(nodes)`) pairs each node with its `"open"`, `"close"` and `"level"` for drawing nested lists in a template, and `get_descendants_group_count(Category, parent)` gives the roots (or children) with their `descendants_count`.
  - **Changing:** `move_node!(node, target, "first-child")` also takes `"last-child"`, `"left"`, `"right"`, `"first-sibling"` or `"last-sibling"`. `delete_node!` deletes the node with its subtree; a plain `delete!` leaves the subtree behind.
  - **Sorted trees:** `Juango.node_order_by(::Type{Category}) = [:name]` keeps siblings sorted (`"-name"` descending), using the `"sorted-child"` and `"sorted-sibling"` positions.
  - **Steps:** a path's steps are 4 characters of 0-9A-Z; `Juango.node_steplen(::Type{Category}) = 6` and `Juango.node_alphabet(::Type{Category}) = "0123456789"` change them (treebeard's `steplen` and `alphabet`), before the tree has rows.
  - **Signals:** `path_updated` (the tree model, with `old_path` and `new_path`) after a branch moves, and `nodes_deleted` (with `pks_to_remove` and `paths_to_remove`) after `delete_node!`, as treebeard's.
  - **Nested sets and adjacency lists:** a model `<: NSNode` (treebeard's `NS_Node`: `lft`, `rgt`, `tree_id` and `depth`, ordered by tree and `lft`) or `<: ALNode` (`AL_Node`: declare `parent = ForeignKey("Category"; null = true, on_delete = :CASCADE)` and `sib_order = PositiveIntegerField()` yourself, ordered by parent and sibling order) takes the same functions. An adjacency list reads a subtree with a query per level, and its `get_tree`, `get_descendants` and `get_ancestors` return vectors. `find_problems` checks a nested-sets tree too, whose `nodes_deleted` carries `removed_ranges`. Multi-table children of these models aren't tree nodes themselves (only of an `MPNode` model), and PostgreSQL's ltree (`LT_Node`) isn't ported.
  - **Bulk and repairs:** `dump_bulk` and `load_bulk` work with nested dicts. `find_problems` and `fix_tree` check and repair the depths and child counts.
  - **Admin:** `register_tree_admin!(Category; options...)` (treebeard's `TreeAdmin`, for an `MPNode` or `NSNode` model) lists the tree in order, each node indented under its parent. The add and change forms get *Position* and *Relative to* fields ("first child of", "before" or "after" a node, or the roots), so a node is added or moved there. Deleting a node, alone or with "Delete selected", deletes its subtree. `movenode_form(Category; data, instance)` and `save_movenode!(form)` give the same form outside the admin (treebeard's `movenodeform_factory`). There's no drag-and-drop.
- **One-to-one fields.** `user.profile` is the object or `nothing` (Django raises), remembered once read, missing included. `user.profile = p` points `p`'s key at the user (save `p`), and `= nothing` clears the key of the one it had. Reading one side caches the other, so `profile.user.profile` makes no second query. `OneToOneField(Place; primary_key = true)` makes the relation the table's key: `restaurant.pk == place.id`, and foreign keys to it store that id.

#### Generic relations

```julia
@model struct Comment
    content_type   = ForeignKey(ContentType)
    object_id      = IntegerField()
    content_object = GenericForeignKey()      # points at any model
    text           = TextField()
end
@model struct Post
    title    = CharField(max_length = 100)
    comments = GenericRelation(:Comment)      # post.comments, filter(Post; comments__text = "x")
end
create(Comment; content_object = post, text = "Nice")
Juango.get_for_model(Post), Juango.model_class(ct)   # ContentType <-> model
```

- **Content types:** `migrate` fills the `ContentType` table, whose migration ships with Juango. Proxy models get rows of their own (`get_for_model(BigPlace; for_concrete_model = false)`), though `get_for_model(BigPlace)` and generic keys use the concrete model's. `get_object_for_this_type(ct; slug = "x")` and `get_all_objects_for_this_type(ct; ...)` query a content type's model (Django's methods of those names; `db = "other"` for another database).
- **The shortcut view.** `path("r/<content_type_id>/<path:object_id>/", contenttypes_shortcut)` redirects to an object's `get_absolute_url`, as Django's `contenttypes.views.shortcut`, and the admin's "View on site" link goes through it. A URL with a scheme is followed as it is; otherwise it gets a domain: with juango.sites, that of the object's site (a `ManyToManyField(Site)`, preferring the current site when it's one of them, or a `ForeignKey(Site)`), else the current site's or the request's host.
- **`GenericRelation`** supports lookups (the join also matches the content type), `Count(:comments)`, `prefetch_related(:comments)`, and deleting the object deletes its comments. `prefetch_related(:content_object)` loads mixed targets with one query per model.
- **Tags on any model** (django-taggit). Add `"juango.taggit"` to `INSTALLED_APPS` (then migrate) and `tags = TaggableManager()` to a model. It's a GenericRelation to `TaggitItem` rows (Django's `TaggedItem`), each pointing at a `TaggitTag` (Django's `Tag`: a unique name and slug), so one set of tags serves every model.
  - **Tagging:** `add_tags!(post, "julia", "web")`, `remove_tags!`, `set_tags!(post, ["julia"])` (or a string such as `julia, "web frameworks"`) and `clear_tags!`. New names make tags, with unique slugs (`web_1` when `web` is taken).
  - **Reading:** `tag_names(post)` and `tags_for(post)`, or `tags_for(Post)` for every tag used on the model. `prefetch_related(posts, :tags)` loads every post's items with their tags in one query, and `tag_names(post)` then reads them without one (tagging the post forgets them).
  - **Querying:** `tagged_with(Post, "julia", "web"; any = false)`, or lookups such as `filter(Post; tags__tag__name = "julia")`. `most_common(Post)` returns `(tag, num_times)` pairs, and `similar_objects(post)` returns the posts sharing the most tags.
  - **Forms:** `TagField()` cleans `julia, "web frameworks"` to `["julia", "web frameworks"]` (`parse_tags`; `edit_string_for_tags` writes it back), and shows a list of tags or names the same way. As taggit's, a `TaggableManager` is editable and required in a form unless `TaggableManager(blank = true)` (`editable = false` keeps it off forms).
  - **Settings and admin:** `TAGGIT_CASE_INSENSITIVE` makes `Julia` and `julia` one tag. The admin lists the tags with their items; its "Merge selected tags" action asks for a tag name (new or existing) and moves the selected tags' uses to it, and "Remove orphaned tags" deletes the unused ones selected. `merge_tags!(tags, "name")` merges outside the admin. `manage.jl remove_orphaned_tags` deletes unused tags, and `manage.jl deduplicate_tags` (with `TAGGIT_CASE_INSENSITIVE`) merges the tags whose names differ only in case.

#### Constraints, database defaults and generated columns

```julia
@model struct Booking
    room = CharField(max_length = 10)
    start = DateField()
    stop = DateField()
    cancelled = BooleanField(default = false)
    code = CharField(max_length = 10, blank = true)
    created = DateTimeField(db_default = Now())          # the database fills it in on INSERT
    room_upper = GeneratedField(expression = Upper(:room), output_field = CharField(max_length = 10))
    Meta(constraints = [
        CheckConstraint(condition = Q(stop__gte = F(:start)), name = "stop_after_start"),
        UniqueConstraint(fields = [:room, :start], condition = Q(cancelled = false), name = "one_per_day"),
        UniqueConstraint(Lower(:code); name = "code_ci_unique"),
    ])
end
```

- Constraints are created and dropped by migrations, enforced by the database, and checked by `full_clean` and model forms, which report a violation as a form-wide error. MySQL/MariaDB can't build conditional or expression unique indexes, so there only the validation applies. `unique_together` is validated the same way now.
- A `UniqueConstraint` can be over any expression of the model's own fields: `Lower(:code)`, `F(:created__date)`, `Desc(Lower(:name))`, `Case(When(Q(cancelled = false); then = F(:room)))`. Validation compares it with the same expression of the object's values. `nulls_distinct = false` makes NULLs clash with each other (`NULLS NOT DISTINCT` on PostgreSQL 15+, validation elsewhere). On PostgreSQL there are also `deferrable`, `include` and `opclasses`. Constraints over a `GeneratedField` are validated from its expression, computed by the database for the object's values.
- A `db_default` field holds `DB_DEFAULT` until the object is saved. The value the database chose is then read back. A `db_default` can be a value, `Now()` (the database's clock at insert time) or an expression without fields: `Pi()`, `ExtractYear(Now())`, `Coalesce(4.5, Pi())`, a `Case`.
- A `GeneratedField` is computed by the database and read back after every `save!`. It can use `F`, literals, `+ - * /`, `Lower`, `Upper`, `Length`, `Coalesce` and `Concat`. `db_persist = false` makes a virtual column; PostgreSQL only has stored ones.

A field can be the primary key instead of `id`, as Django's `primary_key=True`:

```julia
@model struct Country
    code = CharField(max_length = 2, primary_key = true)   # obj.pk == "NZ"; no id column
    name = CharField(max_length = 60)
end
@model struct City
    country = ForeignKey(Country, on_delete = :CASCADE)   # stores the code: city.country_id == "NZ"
end
```

`get(Country; pk = "NZ")`, foreign keys, many-to-many fields, `select_related`, cascades and forms work with it. Saving an object after changing its key writes a new row, as in Django. The admin's change page has the key as an input like any other field, as Django's, so saving it under another key does the same (a composite key stays read-only there).

An auto-incrementing key under another name or column is an `AutoField` with `primary_key = true`, as in Django: `Author_ID = AutoField(primary_key = true, db_column = "Author ID")`, or `id = AutoField(primary_key = true, db_column = "membership_id")` to keep the name `id`. `BigAutoField` and `SmallAutoField` work the same way. Its value is `nothing` until the object is saved, then the number the database gave it, and `obj.pk` is that value. `bulk_create` fills it in too, and a key given by hand moves the sequence past it. `inspectdb` writes such a column (not named `id`) as an `AutoField`. Any other key field may be named `id` too, as in Django: `id = IntegerField(primary_key = true)` for keys you assign yourself, or `id = UUIDField(primary_key = true, default = uuid4)`.

A table can have a composite primary key instead of `id`:

```julia
@model struct OrderLine
    order = ForeignKey(Order, on_delete = :CASCADE)
    product = CharField(max_length = 20)
    qty = IntegerField(default = 1)
    Meta(pk = CompositePrimaryKey(:order, :product))
end
line = get(OrderLine; pk = (order.id, "apple"))     # line.pk == (order.id, "apple")
filter(OrderLine; pk__in = [(1, "apple"), (1, "pear")])
```

Saving with a changed key field writes a new row. As in Django, it can't use multi-table inheritance, and a plain `ForeignKey` or many-to-many field can't point at it: other models point at it with a `ForeignObject`, a relation through fields they already have (Django's multi-column relation):

```julia
@model struct Shipment
    order = ForeignKey(Order, on_delete = :CASCADE)
    product = CharField(max_length = 20)
    line = ForeignObject(OrderLine; from_fields = (:order, :product), related_name = :shipments)
end
s.line; s.line = other_line            # read it, or set order_id and product together
line.shipments                         # the reverse queryset
filter(Shipment; line__qty__gt = 2); filter(OrderLine; shipments__id = 3)
```

`to_fields` defaults to the target's primary key, so a `ForeignObject` can point at any model. Deleting the target applies `on_delete` (`:CASCADE` by default, `:SET_NULL`, `:PROTECT`, `:RESTRICT`, `:DO_NOTHING`). There is no database constraint, and the relation isn't a form field: forms edit the fields it is made of. A many-to-many field's `through` model can link both sides with `ForeignObject`s; such a relation can be read and prefetched, but not changed with `add!` and the rest, as in Django.

The admin supports composite-key models. Their URLs carry the key as `7,apple` (each part escaped as Django's admin does, so a comma inside a value becomes `_2C`; `pk_string(obj)` and `parse_pk(Model, s)` convert). The key fields can be filled in when adding and are read-only afterwards.

#### JSON, arrays, UUIDs, ranges and full-text search

```julia
using UUIDs: uuid4
using Juango.Postgres                                    # CICharField, GinIndex, SearchVector ...

@model struct Event
    data   = JSONField(default = Dict)                  # jsonb on Postgres, JSON text on SQLite
    tags   = ArrayField(CharField(max_length = 20); default = Vector{String})
    token  = UUIDField(default = uuid4)
    email  = CICharField(max_length = 200)              # case-insensitive (citext / NOCASE)
    ages   = IntegerRangeField(null = true)             # also DateRangeField, DateTimeRangeField, DecimalRangeField
    Meta(indexes = [GinIndex(:data), Index(:email; name = "event_email", unique = true)])   # also GistIndex, BrinIndex,
end                                                                                       # SpGistIndex, HashIndex, BloomIndex

# migrations: AddIndexConcurrently / RemoveIndexConcurrently build an index without locking the table
# (the migration then runs outside a transaction, as Django's atomic = False)

filter(Event; data__owner__name = "Ann", data__score__gt = 5)   # JSON key paths (numbers compare as numbers)
filter(Event; data__items__0 = "x", (Symbol("data__items__-1") => "z",)...)   # array indexes; -1 is the last (not MySQL)
filter(Event; data__contains = Dict("active" => true), data__has_key = "owner")
filter(Event; tags__contains = ["julia"], tags__overlap = ["a", "b"], tags__len__gte = 2, tags__0 = "x")
filter(Event; ages__contains = 30, ages__overlap = ValueRange(20, 40))
filter(Post; body__search = "julia web")                        # full-text lookup
annotate(qs; s = SearchVector(:title; weight = "A") + SearchVector(:body)) |> filter(s = SearchQuery("julia"))
order_by(annotate(qs; rank = SearchRank(SearchVector(:title, :body), SearchQuery("julia"))), "-rank")
```

- **Both databases:** these fields and lookups work on Postgres and SQLite. SQLite stores them as JSON text and answers the lookups with its JSON functions. Two limits there: JSON `contains` takes a `Dict` of plain values, and JSON `contained_by` needs Postgres.
- **Full-text search:** `SearchVector`, `SearchQuery` (`search_type = :plain | :phrase | :websearch | :raw`) and `SearchRank` need Postgres. On SQLite the `__search` lookup falls back to matching every word.
- **Ranges:** values are `ValueRange(lower, upper; bounds = "[)")`. Integer and date ranges are stored in canonical `[)` form, as Postgres does. In forms a range is two inputs, `name_0` and `name_1` (Django's RangeWidget); `widget = :text` keeps one "lower, upper" box.
- **UUID primary keys:** `Meta(pk = :uuid)` makes `id` a UUID created by Juango. Foreign keys to such a model use UUID columns, and the admin accepts UUIDs in URLs.
- **Indexes:** `Meta(indexes = [...])` adds named indexes, and migrations track them with `AddIndex`/`RemoveIndex`. GIN indexes apply on Postgres only.
- **`_like` indexes:** on Postgres, a `CharField` or `TextField` (and a varchar primary key or foreign key) with `db_index = true` or `unique = true` also gets a `varchar_pattern_ops`/`text_pattern_ops` index named `<table>_<column>_like`, as Django's, so `startswith`, `contains` and other LIKE lookups can use an index whatever the database's locale. Migrations make, drop and rename it with the column (not for arrays, `citext`, or a non-deterministic collation). Databases created before this keep their old indexes: an `AlterField` that changes the column's index makes it.
- **Postgres extension:** `CICharField` creates the `citext` extension the first time a table needs it (and `HStoreField` the `hstore` one).
- **Partial and expression indexes:** `Index(:handle; name = "...", unique = true, condition = Q(active = true))` indexes only the rows that match, `Index(Lower(:email); name = "...")` indexes an expression, and on Postgres `include = [:field]` and `opclasses = ["varchar_pattern_ops"]` are supported. MySQL/MariaDB skip partial and expression indexes.
- **Comments:** `TextField(db_comment = "...")` and `Meta(db_table_comment = "...")` become database comments on Postgres and MySQL/MariaDB (SQLite has none). Migrations track them.
- **JSON encoding:** `JSONField(encoder = v -> json_text, decoder = text -> value)` writes and reads the value through your functions (Django's `encoder` and `decoder`), in the database and in forms. Without them dates, times and UUIDs are written as text and decimals as numbers, as Django's `DjangoJSONEncoder`, and read back as plain values.
- **Array form fields:** `SimpleArrayField(base; delimiter = ",")` reads a list typed in one box, and `SplitArrayField(base, size; remove_trailing_nulls = false)` one item per input (`name_0`, `name_1`, ...), each cleaned as `base` cleans a value, as contrib.postgres's. Use one for a model's ArrayField with `ModelForm(T; extra_fields = [:tags => SplitArrayField(CharField(max_length = 20), 3)])`.
- **Tablespaces:** `Meta(db_tablespace = "tbl")` puts a model's table (its automatic join tables too) in a PostgreSQL tablespace, and a field's `db_tablespace = "idx"` its index (a `ManyToManyField`'s: its join table's indexes); the `DEFAULT_TABLESPACE` and `DEFAULT_INDEX_TABLESPACE` settings are the defaults (an index without a tablespace of its own goes to `DEFAULT_INDEX_TABLESPACE`, else its table's). PostgreSQL writes `TABLESPACE` / `USING INDEX TABLESPACE` clauses; SQLite and MySQL/MariaDB ignore them, as Django's. Migrations record the ones given (the settings are read when the SQL is made); moving a table or index to another tablespace afterwards is left to `RunSQL`, as Django's migrations don't either.

#### PostgreSQL extras

```julia
using Juango.Postgres

@model struct Booking
    room   = IntegerField()
    during = DateRangeField()
    attrs  = HStoreField(default = Dict)                 # hstore on Postgres, JSON elsewhere
    Meta(constraints = [ExclusionConstraint(name = "no_overlap",
                                            expressions = [(:room, "="), (:during, "&&")])])
end
filter(Booking; attrs__color = "red", attrs__has_key = "size", attrs__contains = Dict("x" => "1"))
filter(Post; title__trigram_similar = "julai", title__unaccent__icontains = "cafe")
order_by(annotate(Post; sim = TrigramSimilarity(:title, "julia")), "-sim")    # also TrigramDistance, Unaccent
```

- `ExclusionConstraint` (GiST or SP-GiST, with an optional `condition`) is enforced by Postgres only. `full_clean` checks it there when the operators are `=` and `&&`. `=` on a plain column inside GiST needs the `btree_gist` extension.
- The trigram lookups and expressions need `pg_trgm`, and `unaccent` needs the `unaccent` extension. Create extensions in a migration with `CreateExtension("name")` or `HStoreExtension()`, `TrigramExtension()`, `UnaccentExtension()`, `BtreeGistExtension()`, `BtreeGinExtension()`, `CITextExtension()`, `BloomExtension()`, `CryptoExtension()`. Other PostgreSQL operations: `CreateCollation(name, locale; provider, deterministic)` / `RemoveCollation`, and `AddConstraintNotValid(table, check)` (existing rows aren't checked) followed later by `ValidateConstraint(table, name)`. These operations do nothing on other databases.

Computed attributes for templates (and `obj.name` in Julia) use `tattr`, and `tattr!` makes one settable, in assignments and constructors (`Sample(well = "B3")`, `create`, `bulk_create`):

```julia
Juango.tattr(p::Post, ::Val{:summary}) = first(p.body, 100)
Juango.tattr(s::Sample, ::Val{:well}) = well_name(s.position)
Juango.tattr!(s::Sample, ::Val{:well}, v) = (s.position = well_position(v))
```

Values that aren't fields and aren't saved go in `instance_cache(obj)`, a `Dict` on the object that `obj.name` and `{{ obj.name }}` read after the fields and relations: `get!(() -> expensive_total(order), instance_cache(order), :total)`. It stays through `refresh!` (as a Django object's own attributes do). Assigning to a name that's neither a field nor a `tattr!` is still an error, so typos don't pass silently.

### Apps

An app bundles models, views, URLs, templates, static files, translations, migrations and management commands, so a project can install it as a unit. `julia --project manage.jl startapp blog` creates one:

```
blog/
  Blog.jl          module Blog; const APP = App("blog"; mod = @__MODULE__, path = @__DIR__, urls = () -> urlpatterns)
  models.jl  admin.jl  views.jl  urls.jl  tests.jl
  templates/blog/  static/blog/  migrations/
```

Install it in `project.jl` and the settings:

```julia
include(joinpath(BASE_DIR, "blog", "Blog.jl")); using .Blog

configure!(INSTALLED_APPS = ["juango.admin", "juango.auth", "juango.contenttypes", "juango.sessions",
                             "juango.messages", Blog.APP], ...)
urlpatterns = [path("blog/", include_urls(Blog.APP)), ...]     # namespaced: {% url 'blog:index' %}
```

- **Models** defined in the app's module get its label: `model_label(Blog.Post) == "blog.Post"` and `get_model("blog.post")`. The label also applies to content types and permission names (`blog.add_post`).
- **Migrations** go in `blog/migrations/`. `makemigrations blog` writes them there, and plain `makemigrations` covers the project and every installed app.
- **Templates, static files and translations** are found in each app's `templates/`, `static/` and `locale/`, after the project's own directories. Set `APP_DIRS = false` to turn this off. `collectstatic` copies every static file into `STATIC_ROOT` for production.
- **`ready`** (`App(...; ready = () -> connect!(post_save, ...))`) runs once, when the app is installed. Use it to connect signals.
- **Commands**: `App(...; commands = Dict("import_posts" => ("Import posts from a feed", args -> ...)))` adds `manage.jl import_posts`.
- **`requires`** lists other apps that must be installed. `manage.jl check` reports any that are missing.

Juango's own features are apps too: `juango.admin`, `juango.auth`, `juango.contenttypes`, `juango.sessions` and `juango.messages`, all installed by default, plus the optional `juango.sites` and `juango.flatpages` (which needs sites). Each owns its models and migrations, as in Django: `auth.User`, `auth.Group`, `auth.Permission`, `contenttypes.ContentType`, `sessions.SessionRecord`, `admin.LogEntry` and `flatpages.FlatPage`, with permission names such as `auth.change_user`. A project can leave any of them out. That app's tables are then not created, and its URLs (`Admin.urls()` and `auth_urls()` refuse to run) and commands (`createsuperuser`, `changepassword`, `clearsessions`) go too. `manage.jl check` reports apps whose requirements are missing (admin needs auth, contenttypes, sessions and messages; auth needs contenttypes). `installed_apps()`, `is_installed("blog")`, `get_app("blog")` and `app_models("blog")` query the registry.

### Migrations

Migrations are versioned, reviewable files that move the database schema forwards and backwards:

```sh
julia --project manage.jl makemigrations          # writes migrations/0002_post_status.jl
julia --project manage.jl sqlmigrate 0002         # the SQL it will run (--backwards for the reverse)
julia --project manage.jl migrate                 # apply everything pending
julia --project manage.jl migrate 0001            # go back to 0001, unapplying 0002 and later
julia --project manage.jl migrate zero            # unapply all of the project's migrations
julia --project manage.jl showmigrations          # [X] applied, [ ] pending (showmigrations blog --plan: one app, in order)
julia --project manage.jl migrate --plan          # what migrate would do, without doing it
julia --project manage.jl migrate --check         # exit status 1 if any migration is unapplied (for deploy scripts)
julia --project manage.jl sqlflush                # the SQL flush would run; sqlsequencereset <app> moves id sequences (PostgreSQL)
```

`makemigrations` compares your models with the state the existing migration files describe and writes the difference as operations. These are `CreateModel`, `DeleteModel`, `RenameModel`, `AddField`, `RemoveField`, `AlterField` and `RenameField`. When a column (or table) disappears and an identical one appears under a new name, it asks whether you renamed it (a table counts as identical when its columns' definitions match, so a table renamed together with a column is asked about both). With `--noinput` the answer is no. A model whose table name changed (a new `Meta(table = ...)`, or the default name) is renamed without asking. A model's table is `<app label>_<model name>` (`blog_post`), as Django's, unless `Meta(table = ...)` names one; many-to-many join tables add the field's name (`blog_post_tags`). A generated file looks like this:

```julia
using Juango.Migrations

Migration(
    dependencies = [("project", "0001_initial")],
    operations = [
        RenameField("post", "title", "headline"),
        AddField("post", Column("status", :string; default = "d", max_length = 1)),
    ],
)
```

- **Data migrations.** `makemigrations --empty --name backfill` writes a file to fill in with `RunSQL(forward, backward)` or `RunJulia(forward_fn, backward_fn)`. A `RunSQL` string may hold several statements separated by `;`, or give a vector of statements and `(sql, params)` pairs with `?` placeholders. A `RunJulia` function that takes an argument gets the models as they were at that point in history, so it doesn't depend on today's model structs:

  ```julia
  RunJulia(apps -> begin
      Post = get_model(apps, "blog", "Post")
      for p in objects(Post)                      # rows with the columns of that time
          p.slug = lowercase(replace(p.title, " " => "-")); save!(p)
      end
  end)
  ```

  Historical models support `objects`, `filter`/`get`/`count` with column lookups, `create`, `save!`, `update!(Model, (; lookups...); values...)` and `delete!`. Rows have their columns (`p.author_id`) and relations as they were then: foreign keys (`p.author`, and `p.author = a`), many-to-many fields with an auto-created join table (`p.tags`, with `add!`, `remove!` and `clear!`), and reverse accessors named `<model>_set` (`a.post_set`, which also takes `filter`, `count` and `create`). Historical states don't keep `related_name` or methods.
- **Operations of your own**, as Django's custom operations: a struct `<: Juango.Migrations.Operation` with a method of `Juango.Migrations.forwards(op, backend, from, to, deferred)` returning SQL strings or functions to call, and as needed `backwards` (without it, irreversible), `state_forwards!(op, state, app)` (when it changes the models' state, so `makemigrations` knows) and `describe(op)`. Use it in a migration file by its full name (`Main.LabOps.Backfill("plates")`); the optimizer moves nothing across it, and the writer writes it from its fields.
- **Squashing.** `squashmigrations blog 0004` (or `manage.jl squashmigrations blog 0004`) writes one migration that replaces 0001 to 0004. Tables created in the range become a single `CreateModel`. Databases that applied all or none of the originals use it, the rest keep the originals. When every database has moved past it, delete the old files and the `replaces` line. Ranges with `RunSQL`/`RunJulia` are refused.
- **Optimizing.** `optimizemigration blog 0005` rewrites one migration with fewer operations. An `AddField` absorbs later `AlterField`s of its column, an `AddField` followed by `RemoveField` cancels out, repeated `AlterField`s collapse, and tables created and changed in the migration become one `CreateModel`. `--check` only reports. `makemigrations --update` folds new model changes into the latest migration, as long as it hasn't been applied.
- **`SeparateDatabaseAndState(database_operations = [...], state_operations = [...])`** runs SQL changes and state changes separately. For example, it can start managing a table that already exists, or move a model between apps without touching its table.
- **Pruning.** After you delete migration files that a squashed migration replaced, `migrate blog --prune` (or `migrate(app = "blog", prune = true)`) removes their records from the history.
- **Transactions.** Each migration runs in a transaction. If it fails, nothing is applied. `Migration(atomic = false, ...)` runs one outside a transaction (Django's `atomic = False`), for a long data migration done in batches: each statement takes effect as it runs, and a failure leaves what ran before it. In such a migration `RunJulia(f; atomic = true)` still runs `f` in a transaction of its own (Django's `RunPython(atomic=True)`). On SQLite the foreign keys are off for the migration either way, and checked at the end. A migration with `AddIndexConcurrently` runs outside a transaction without being told.
- **`RunSQL(sql, reverse; state_operations = [...])`** tells the migration state what the SQL did (`state_operations = [CreateModel("legacy"; ...)]` after a hand-written `CREATE TABLE`), as Django's.
- **SQLite.** SQLite can't alter or drop columns in place, so those changes rebuild the table: create a copy, move the rows, then swap. On Postgres they are ordinary `ALTER TABLE` statements.
- **Defaults and existing rows.** A field's `default` is the ORM's, never the column's (as Django's); only `db_default` is a column `DEFAULT`. When `AddField` adds a column to a table with rows, they get the `db_default`, else the `default` (a callable default, such as `default = uuid4`, is called once, so every row gets the same value), through a temporary `DEFAULT` that is dropped again. A named callable default is kept in the migration by its full name (`default = Juango.UUIDs.uuid4`, `default = callable_ref("MyApp.make_code")`); an anonymous function can't be written, so it stays out of the migrations and `makemigrations` calls it once for the rows there when it adds the column. JSON, array, range and UUID defaults are kept too.
- **Questions for a new NOT NULL column.** As Django's, `makemigrations` asks for a one-off default when a model gets a NOT NULL column without a default (or a nullable column becomes NOT NULL), unless it's a blank text field or an `auto_now` one (the current time fills the rows). Type a Julia value (or `Juango.timezone_now`); it fills the existing rows and isn't kept (`preserve_default = false`). Or quit and add a default. `--noinput`, or no terminal, can't ask: adding such a column stops `makemigrations` with exit status 3 ("Field 'x' on model 'y' not migrated: it is impossible to add a non-nullable field without specifying a default."), and a column made NOT NULL is written as it is and logged. A column added or made NOT NULL without any default isn't filled with zero values, as Django's: the database refuses it while the table has rows (or NULLs; MySQL gives new columns its implicit default). A blank text or binary field's rows get `""`, an `auto_now` or `auto_now_add` field's the current time (Django's `effective_default`, also for a hand-written `AddField`): the migration state keeps `blank` for such NOT NULL text and binary columns (`Column(...; blank = true)`) and `auto_now` for date, datetime and time columns (`Column(...; auto_now = true)`, both kinds of field), and compares them, as Django's, so changing only `blank` or `auto_now` makes an `AlterField` that changes nothing in the database. The field's other attributes that never reach the database (`verbose_name`, `help_text`, `choices`, `validators`...) aren't in Juango's migration state: changing them makes no migration, where Django's writes an `AlterField`. `sync_models!` (apps without migrations) still fills a new NOT NULL column with its type's zero value, and drops the temporary default again (not on SQLite, whose ALTER TABLE can't drop it: there the column keeps it). Questioners for code: `MigrationQuestioner`, `InteractiveMigrationQuestioner`, `NonInteractiveMigrationQuestioner` (`makemigrations(questioner = ...)`; a plain function still answers the rename questions only, and asks for no one-off defaults).
- **Old column defaults.** Juango versions before #455 wrote a field's `default` into the column. `manage.jl remove_stale_defaults [--dry-run] [--database alias]` drops every column `DEFAULT` of the models' tables that isn't a `db_default` (on SQLite it makes such tables again from their stored definitions, without those DEFAULT clauses: columns the model doesn't know, constraints, indexes, triggers and the AUTOINCREMENT counter stay; this also drops the temporary defaults `sync_models!` leaves on SQLite). Django never wrote such defaults, so it has no counterpart.
- **Conflicts.** Two branches that both added a migration conflict. `migrate` refuses to run, and `makemigrations --merge` writes a merge migration.
- **Checking in CI.** `makemigrations --check` exits with status 1 if models have changes without a migration.
- **What's tracked.** Only schema attributes are tracked: column type, `null`, database default, `unique`, `db_index` and the foreign key target, and what fills a new column's rows: the field's `default`, `blank` (NOT NULL text and binary columns) and `auto_now` / `auto_now_add` (#469). Changing `choices`, `help_text`, `verbose_name` or validators never creates a migration (Django's writes an `AlterField` that changes nothing in the database).

**Apps.** Juango's own apps (`auth`, `contenttypes`, `sessions`, `admin`, `flatpages`) ship their migrations with Juango, and they are applied only for installed apps. Models defined in an `App`'s module use that app's `migrations/` folder (see Apps). Your other models are the `project` app, stored in `settings.MIGRATIONS_DIR` (`startproject` sets it to `<project>/migrations`). A model can also opt into another app with `Meta(app_label = "billing")` plus `MIGRATION_MODULES = Dict("billing" => "path/to/dir")`.

**No migration files yet?** An app without migration files is synchronised: missing tables and columns are created and nothing is altered, which is how Juango worked before migrations existed. A column added to a table with rows fills them as `AddField` does (the temporary `DEFAULT` stays on SQLite, which can't drop it). `migrate --sync` does that for every app. When you switch an existing database over, run `makemigrations`, then `migrate`. Initial migrations whose tables and columns already exist are marked as applied ("FAKED") instead of run, as Django's `--fake-initial` does. Juango does this by default; pass `--no-fake-initial` (`fake_initial = false`) to run them anyway. `migrate --fake` records migrations without running them, as in Django.

#### Migration safety

Some migrations are fine on a laptop and break a running site: the code of the previous release keeps serving requests while they run. `makemigrations` warns when it writes one, and `manage.jl check --tag migrations` reports the unapplied ones (`MIGRATION_LINT = :error` makes that fail CI; `false` turns it off). The safe sequences:

| Warning | Problem | Safe way |
|---|---|---|
| `migrations.W001` | A NOT NULL column without a database default: inserts by the old code fail. | Add it with `null = true` (or `db_default`), deploy, backfill, then make it NOT NULL. |
| `migrations.W002` | Removing a column or table the old code still uses. | Deploy the code without the field or model first (`SeparateDatabaseAndState` drops it from the state), then drop it in a later migration. |
| `migrations.W003` | Renaming a column or table. | Keep the database name (`db_column`, `Meta(table = ...)`), or add the new column, write both, backfill, switch, drop the old one. |
| `migrations.W004` | Changing a column's type rewrites the table under a lock. | A new column of the new type, backfilled, then switch over. |
| `migrations.W005` | An index (or unique constraint) built without CONCURRENTLY blocks writes on PostgreSQL. | `AddIndexConcurrently`, in a migration of its own. |
| `migrations.W006` | SET NOT NULL scans the table under a lock. | On PostgreSQL: `CHECK (col IS NOT NULL) NOT VALID`, `VALIDATE CONSTRAINT`, then `SET NOT NULL`. |
| `migrations.W007` | An AlterField may rebuild the table on MySQL/MariaDB. | Check it's INSTANT/INPLACE on your server, or run it at a quiet time. |

Changes to tables created in the same migration, and initial migrations, are fine. A migration file containing `# juango: allow-unsafe` is accepted as it is (a small table, a maintenance window).

### Database backends

The ORM talks to the database through a `DatabaseBackend`. Each backend supplies the driver calls, its SQL dialect (quoting, column types, lookups, `LIMIT`, inserts that return ids) and the introspection that `migrate()` needs. SQL is written by hand, with no query builder in between.

```julia
configure!(DATABASE = "db.sqlite3")             # SQLite file (the default backend)
configure!(DATABASE = ":memory:")               # in-memory SQLite
configure!(DATABASE = "sqlite:///db.sqlite3")   # the same, as a URL
configure!(DATABASE = "postgresql://user:pass@localhost:5432/mydb")   # PostgreSQL
configure!(DATABASE = MyBackend(...))           # any DatabaseBackend instance
```

A setting can also be a Dict, as Django's `DATABASES` entries: `"URL"` (any of the above) and `"TIME_ZONE"`. With `USE_TZ`, a database without time zone support of its own (SQLite, MySQL) then keeps its datetimes as local times of that zone instead of UTC (a legacy database another program writes, say), and date lookups convert from it. PostgreSQL converts aware datetimes itself, so there it changes nothing; without `USE_TZ` it is refused, as Django's.

```julia
configure!(USE_TZ = true, DATABASE = Dict("URL" => "mysql://.../legacy", "TIME_ZONE" => "Europe/Paris"))
```

SQLite takes Django's `"OPTIONS"` in a Dict setting: `"timeout"`, the seconds a statement waits for a lock another connection holds (a second server process, `manage.jl`, `db_worker`) before it fails with "database is locked" (5 by default, as Django's); `"transaction_mode"`, how transactions begin (`"DEFERRED"`, `"IMMEDIATE"` or `"EXCLUSIVE"`; IMMEDIATE takes the write lock at `BEGIN`, so a transaction that reads and then writes waits for the lock instead of failing); and `"init_command"`, statements run on each new connection (pragmas).

PostgreSQL takes Django's `"OPTIONS"` too: `"isolation_level"` (`"read committed"`, the server's default, `"repeatable read"`, `"serializable"` or `"read uncommitted"`), `"assume_role"` (each connection runs `SET ROLE`), `"pool"` (below) and any libpq connection parameter, such as `"sslmode"`, `"sslrootcert"`, `"sslcert"`, `"sslkey"`, `"passfile"`, `"service"`, `"connect_timeout"`, `"application_name"` or `"options"` (added to Juango's own session settings). They add to, or override, the URL's query parameters; `client_encoding` stays UTF8. MySQL/MariaDB's are below. An unknown option is an `ImproperlyConfigured` error, and the settings check reports it.

```julia
configure!(DATABASE = Dict("URL" => "postgresql://app@db.internal/shop",
                           "OPTIONS" => Dict("sslmode" => "verify-full", "sslrootcert" => "/etc/ssl/db-ca.pem",
                                             "isolation_level" => "repeatable read", "assume_role" => "shop_owner")))
```

```julia
configure!(DATABASE = Dict("URL" => "db.sqlite3",
                           "OPTIONS" => Dict("timeout" => 20, "transaction_mode" => "IMMEDIATE",
                                             "init_command" => "PRAGMA synchronous=NORMAL; PRAGMA cache_size=-20000;")))
```

#### MySQL and MariaDB

```sh
julia --project -e 'using Pkg; Pkg.add("MySQL")'
```

```julia
using Juango
using MySQL          # loads Juango's MySQL driver
configure!(DATABASE = "mysql://user:password@localhost:3306/mydb")    # or mariadb://
```

Each connection sets `sql_mode` (`ANSI_QUOTES`, `PIPES_AS_CONCAT`, `NO_BACKSLASH_ESCAPES`, `STRICT_TRANS_TABLES`), so queries mean the same as on the other databases, and the READ COMMITTED isolation level, as Django's. A Dict setting's `"OPTIONS"` are Django's: `"isolation_level"` (`"read committed"`, `"repeatable read"`, `"serializable"`, `"read uncommitted"`, or `nothing` for the server's default), `"init_command"` (a statement run on each new connection, after Juango's own: `"SET default_storage_engine=INNODB"`), `"charset"` (utf8mb4), `"ssl"` (`Dict("ca" => ..., "cert" => ..., "key" => ..., "capath" => ..., "check_hostname" => true)`), `"ssl_mode"`, `"unix_socket"`, `"read_default_file"`, `"read_default_group"`, `"connect_timeout"`, `"read_timeout"`, `"write_timeout"` and `"pool"`. The URL's query may give `unix_socket`, `charset`, `ssl_ca`, `ssl_cert`, `ssl_key`, `ssl_mode` and `connect_timeout` too; `manage.jl dbshell` passes them on to `mysql`. Some differences remain:

- **Case-insensitive `exact`.** String comparisons follow the column collation, which is case-insensitive by default, so `exact` ignores case, as in Django on MySQL. `contains`, `startswith` and `endswith` are case-sensitive.
- **No transactional DDL.** A migration that fails halfway keeps the steps that already ran.
- **JSON storage.** `JSONField` uses JSON columns, and arrays and ranges are stored as JSON with the same lookups.
- **No full-text search expressions.** The `__search` lookup matches words instead, and GIN indexes are skipped.
- **Tested on MariaDB 11.** MySQL 8 should work, but `DROP INDEX IF EXISTS`, used by some migrations, is MariaDB-only. On MySQL 8.0.13 and later a JSON, TEXT or BLOB column's DEFAULT is written as an expression, `DEFAULT ('...')`, as MySQL needs (MariaDB takes the literal); Juango asks the server which it is. As Django's `skip_default`, a column added to a table with rows gets no temporary DEFAULT for `""` in a TEXT or BLOB column (MySQL gives the rows `""` itself), nor any for a JSON, TEXT or BLOB column on MySQL before 8.0.13 or MariaDB before 10.2.1, which take none: an UPDATE writes the rows' value instead.

#### Connections

PostgreSQL and MySQL use a connection pool, and SQLite uses one shared connection.

- **Sharing.** A query borrows a connection and returns it. Queries from different tasks run at the same time, because the Postgres driver waits cooperatively and MySQL.jl uses Julia sockets.
- **Transactions.** `atomic` keeps one connection for its task until the transaction ends, so other tasks don't see its changes until it commits. Tasks you start inside a transaction get their own connections.
- **Settings:**
  - `DATABASE_POOL_SIZE` (10): connections per process.
  - `DATABASE_POOL_TIMEOUT` (30 s): how long to wait for a free connection before raising `PoolTimeout`.
  - `CONN_MAX_AGE` (600 s): close connections idle longer than this (`0` closes after every use, `nothing` keeps them).
  - `CONN_HEALTH_CHECKS` (true): ping a connection that sat idle before reusing it, so connections dropped by a server restart are replaced.
  - Per database, as Django's: a Dict setting's `"CONN_MAX_AGE"` and `"CONN_HEALTH_CHECKS"` override the global ones for that database, and its `"OPTIONS"` `"pool" => Dict("max_size" => 20, "timeout" => 10)` sets its own pool size and wait (PostgreSQL and MySQL).
- **Monitoring.** `pool_status()` reports the pool's size and how many connections are in use and idle.

#### Multiple databases

```julia
configure!(DATABASES = Dict("default" => "postgresql://localhost/app",
                            "replica" => "postgresql://replica/app",
                            "archive" => "archive.sqlite3"))
migrate(database = "archive")                       # manage.jl migrate --database archive

using_db(objects(Post), "replica")                  # one queryset
save!(post; db = "archive")                         # one save
using_db("archive") do                              # everything in the block
    create(Post; title = "old")
end
atomic(db = "archive") do ... end                   # a transaction on that database
```

Without `DATABASES`, `DATABASE` is the "default" database. Each database has its own connections and transactions. An object remembers the database it was loaded from or saved to: saving it again, `refresh!` and following its relations use that database. Saving an object together with a related object from another database raises an error, unless a router allows the relation.

Routers (`DATABASE_ROUTERS`) choose a database for each model. A router is any value whose type has methods of `Juango.db_for_read`, `db_for_write`, `allow_relation` and `allow_migrate`. Each returns an alias (or `true`/`false`), or `nothing` to leave the decision to the next router:

```julia
struct PrimaryReplica end
Juango.db_for_read(::PrimaryReplica, ::Type) = "replica"
Juango.db_for_write(::PrimaryReplica, ::Type) = "default"
Juango.allow_migrate(::PrimaryReplica, db, app_label; model = nothing) = db == "default"
configure!(DATABASE_ROUTERS = [PrimaryReplica()])
```

A router that needs the object at hand defines the three-argument form, as Django's hints: `hints` is `(instance = obj,)` when an object is saved or deleted, when an unsaved object is related to a saved one, and for a relation's queryset (`post.comments`: the post), else empty:

```julia
Juango.db_for_write(::Sharding, T, hints) = haskey(hints, :instance) ? shard_of(hints.instance) : nothing
```

An explicit database (`using_db`, `db = ...`) beats a `using_db` block, which beats the routers, which beat the object's own database: with a router, `save!` of an object read from the replica writes to the router's database, as Django's. Without one, objects stay on their database, and relations use their object's. `allow_relation` is asked for every relation assigned (`false` refuses it, even between unsaved objects); with no opinion, objects of two databases are refused. Where `allow_migrate` says no, `migrate` records an app's migrations without running them, and `loaddata`/`dumpdata(database = ...)` skip that model's objects (`name.<database>.json` fixtures load into that database only). The model signals name the database as `database` (Django's `using`).

#### PostgreSQL

PostgreSQL works out of the box: Juango talks to libpq, the PostgreSQL client library, directly (it comes with Juango as `LibPQ_jll`). Point `DATABASE` at the server:

```julia
using Juango
configure!(DATABASE = "postgresql://user:pass@localhost:5432/mydb")
```

The URL is passed to libpq, so its query parameters work (`postgresql:///mydb?host=/var/run/postgresql` for a Unix socket), and the usual `PG*` environment variables and `~/.pgpass` apply. Juango doesn't use LibPQ.jl: its dependencies invalidated thousands of compiled methods when they loaded, which made a PostgreSQL project start several times more slowly than an SQLite one. Errors other than constraint violations raise `DatabaseError(msg, sqlstate)`.

The database must already exist (`createdb mydb`). `migrate()` creates the tables. Postgres uses native types: `BOOLEAN`, `TIMESTAMP`, `DATE`, `DOUBLE PRECISION`, `BIGINT` identity primary keys, and `VARCHAR(n)` for `CharField(max_length=n)`. Foreign keys become real constraints (`DEFERRABLE INITIALLY DEFERRED`). Deletes still cascade through the ORM according to `on_delete`, so `:DO_NOTHING` raises `IntegrityError` while referencing rows still exist. Case-insensitive lookups use `ILIKE`.

SQLite stores booleans as 0/1 and timestamps as ISO-8601 text. The ORM converts both ways, so model code doesn't change between backends.

Write raw SQL with `?` placeholders: `Juango.execute("SELECT * FROM post WHERE id = ?", [1])`. Each backend rewrites `?` into its own placeholder style. Constraint violations raise `IntegrityError` on every backend.

To add a backend, subtype `Juango.DatabaseBackend`, implement the driver methods, override any dialect methods that differ from standard SQL, and call `register_backend!("scheme", url -> MyBackend(url))`. The interface is documented at the top of `src/db/connection.jl`. The implementations are in `src/db/backends/` (the PostgreSQL driver is `libpq.jl`), with the MySQL driver in `ext/`.

Run the test suite against another database with `JUANGO_TEST_DATABASE`:

```sh
JUANGO_TEST_DATABASE=postgresql://localhost/postgres julia --project -e 'using Pkg; Pkg.test()'
```

For Postgres, the tests create a throwaway database `juango_test_<pid>` on that server and drop it afterwards. They never touch the database named in the URL.

### URLs and views

Views are plain functions `req -> response`. URL captures arrive as keyword arguments. A view may also return a `String` (HTML) or a `Dict`/`Vector`, which becomes JSON.

```julia
home(req) = render(req, "home.html", Dict("posts" => filter(Post; published=true)))
post_detail(req; slug) = render(req, "post.html", Dict("post" => get_object_or_404(Post; slug)))
api(req) = [Dict("title" => p.title) for p in objects(Post)]

urlpatterns = [
    path("", home; name="home"),
    path("posts/<slug:slug>/", post_detail; name="post"),
    path("posts/new/", login_required(CreateView(Post; fields=[:title, :slug, :body, :author])); name="post_new"),
    path("api/posts/", require_GET(api)),
    path("blog/", include_urls(blog_patterns; namespace="blog")),
    path("accounts/", Juango.auth_urls()),      # login / logout views
    path("admin/", Admin.urls()),
]

configure!(ROOT_URLCONF=urlpatterns, DATABASE="db.sqlite3", TEMPLATE_DIRS=["templates"])
```

Query-string parameters can be read typed, so junk in the URL is a 400 Bad Request instead of a 500 from `parse`: `query_param(req, :page, Int; default = 1)`, `query_param(req, :since, Date)` (required: missing is a 400 too), `query_param(req, :sort, Symbol; default = :name, choices = (:name, :date))`, and `Vector{Int}` for a repeated parameter. `Bool`, `Float64`, `Decimal`, `DateTime` and `String` work as well.

Converters: `str int slug path uuid`, plus `register_converter!`.

An app mounted more than once gets an application namespace and an instance namespace per mount,
as Django's `app_name`: `include_urls(blog_patterns; app_name = "blog", namespace = "news")`. Then
`reverse_url("blog:post", 3)` and `{% url 'blog:post' 3 %}` give the instance the current request
is in, or `current_app = "news"`, or the instance named like the app, else the last one mounted.
Namespaces nest (`"inc:testapp:post"`), each one resolved in turn, as Django's; a namespace mounted
twice at one level is the first one.

`reverse_url` reverses as Django's `reverse`: a `re_path`'s regex gives the URLs it can match (an
optional group with or without it, `places?` as `place`, a character class as its first character),
and a candidate is kept only if the whole pattern, includes and all, matches it. A name used by
several patterns tries the last first, then the one the arguments fit; a pattern's extra kwargs
(`re_path(...; name = "x", arg2 = 1)`) may be passed and must agree. It also takes the view itself
(`reverse_url(article_detail; id = 3)`), `query` (a Dict, NamedTuple, pairs or a `QueryDict`) and
`fragment`. A `re_path` with only unnamed groups gives them to `resolve(...).args`.

`redirect(to)` and `resolve_url(to)` take a URL, a URL name (reversed with the arguments), or a model instance with `get_absolute_url`. As in Django, a name that doesn't reverse is a `NoReverseMatch`, unless it looks like a URL (it has a `/` or a `.`). `redirect(to; preserve_request = true)` keeps the method and body with a 307, or a 308 when permanent. Redirect URLs are percent-encoded to ASCII (`iri_to_uri`). `get_object_or_404` and `get_list_or_404` take a model, a queryset or a related manager, and say so if they're given anything else.

View decorators besides `require_GET`/`require_POST`/`require_safe` and `login_required`:
`csrf_exempt`, `csrf_protect` (for projects without the middleware), `ensure_csrf_cookie` (which also works without the middleware),
`xframe_options_exempt`/`_deny`/`_sameorigin`, `gzip_page`, `never_cache`, `cache_page`,
`no_append_slash` and `sensitive_post_parameters(view, "card")` (masked in the error reports when DEBUG is off,
as Django's: the 500 emails; Juango's own views that take a password or token, the OTP login and JuangoREST's `obtain_auth_token` among them, are marked so; `sensitive_variables` is accepted and does nothing, Julia's frames having no variables). `set_signed_cookie!(resp, name, value)` and `get_signed_cookie(req, name; max_age)`
keep a cookie the client can read but not change. `HttpResponseGone`, `HttpResponseNotModified`
and `HttpResponseServerError` complete the response shortcuts.

Requests and responses follow Django's rules:

- **QueryDict.** `req.POST` holds a form's fields: it's filled only from an `application/x-www-form-urlencoded` or `multipart/form-data` body, as Django's; any other body, or one sent without a Content-Type, leaves it empty and stays in `req.body`. Only a POST fills it (and `req.FILES`), as Django's: a PUT's or PATCH's form stays in `req.body`, and `Juango.parse_form_body(req)` reads it, giving `(QueryDict, FileDict)` (JuangoREST's FormParser and MultiPartParser read PUT and PATCH forms so). `req.GET` and `req.POST` keep their keys in order, and a `+` decodes as a space. Besides `getlist`, there are Django's `setlist!`, `appendlist!`, `setlistdefault!`, `lists` and `update!` (which appends, as Django's does), and `urlencode(q; safe = "/")`. Bytes that aren't UTF-8 decode as U+FFFD.
- **Headers.** A header name or value with a newline in it throws `BadHeaderError`, so a request value copied into a header can't add headers of its own. A value that isn't Latin-1 is MIME-encoded. `delheader!` removes a header.
- **Redirects.** `HttpResponseRedirect` and `redirect` refuse a URL whose scheme isn't http, https or ftp (`javascript:`, `data:`, `file:`...), or one longer than 2048 characters. They throw `DisallowedRedirect`, which is answered with 400 and logged to `juango.security.DisallowedRedirect`. `allowed_schemes` changes the list.
- **Cookies.** A cookie value containing `;`, `,`, spaces and the like is quoted, and the request's cookies are parsed as Django's `parse_cookie` reads them. `max_age` takes a number or a `Period`. An `expires` date sets Max-Age as well, so the two can't both be given. `samesite` must be Lax, Strict or None. Deleting a `__Secure-` or `__Host-` cookie, or one with SameSite=None, marks it Secure.
- **Responses.** The status must be from 100 to 599. Content can be text, bytes, a list of chunks or a generator, and `write(resp, s)` and `writelines(resp, chunks)` add to the body. `content_disposition` writes Django's Content-Disposition header.

#### Transactions, error pages and TemplateResponse

```julia
configure!(ATOMIC_REQUESTS = true)                 # each view in a transaction (or a list of database aliases)
path("report/", non_atomic_requests(report))       # this one manages its own transactions

configure!(HANDLER404 = (req; exception) -> render(req, "errors/404.html"; status = 404),
           HANDLER500 = req -> HttpResponse("Sorry!"; status = 500))   # also HANDLER400, HANDLER403

article(req; id) = TemplateResponse(req, "article.html", Dict("article" => get(Article; id)))
Juango.process_template_response(::typeof(MyMiddleware), req, resp) = (resp.context_data["ad"] = pick_ad(); resp)
```

- **`ATOMIC_REQUESTS`.** If the view throws, its transaction is rolled back and the error page is shown, as in Django.
- **Error views.** Without them, the `404.html`, `403.html`, `400.html` and `500.html` templates are used. With `DEBUG`, 404s and 500s show the debug pages instead. An error view that fails itself falls back to the built-in page. `manage.jl check` reports error views with the wrong signature.
- **The DEBUG 500 page.** As Django's, it shows:
  - the exception and the exceptions it was raised while handling;
  - each frame, innermost first, with its argument types and the source around the line: your code open, Juango's dimmed, Base's and packages' folded;
  - for an error while rendering a template, the template and line, with the source around it;
  - the request and the settings, with anything that looks secret masked (the session cookie, passwords in database URLs, settings, headers, cookies and session keys named like API, AUTH, KEY, TOKEN, SECRET, PASS or SIGNATURE);
  - a copy-and-paste text version. A request that doesn't accept HTML (`Accept: application/json`) gets that text as `text/plain`.

  The same text is what `mail_admins` sends for a 500 when DEBUG is off. Julia's backtraces don't keep local variables, so unlike Django's page it has none.
- **Custom error reports.** As Django's: `DEFAULT_EXCEPTION_REPORTER_FILTER` (default `SafeExceptionReporterFilter`) decides what's masked. `SafeExceptionReporterFilter(cleansed_substitute = "XXX", hidden_settings = r"PASS|DATABASE"i)` changes the mask and the names it hides; a filter of your own subtypes `ExceptionReporterFilter` (with those two fields) and adds methods for `Juango.is_active(f, req)` (default: DEBUG is off), `Juango.get_post_parameters(f, req)`, `Juango.cleanse_setting(f, key, value)`, `Juango.get_safe_settings(f)`, `Juango.get_safe_request_meta(f, req)` or `Juango.get_safe_cookies(f, req)`. `DEFAULT_EXCEPTION_REPORTER` (default `ExceptionReporter`) makes the page and the email text: a reporter of your own subtypes `AbstractExceptionReporter`, is made as `MyReporter(req, exception, backtrace; is_email)`, and defines `Juango.get_traceback_html(r)` and `Juango.get_traceback_text(r)` (with a field `base::ExceptionReporter` the one it leaves out is the default's). Both settings take the value, its type or a dotted name (`"Main.MyReporter"`, Django's `"django.views.debug.ExceptionReporter"`). A view can set them for its request: `req.exception_reporter_filter = MyFilter()`, `req.exception_reporter_class = MyReporter`; the logging `mail_admins` handler takes `"reporter_class"`. `technical_500_response(req, exception, backtrace)` makes the page from a view of your own. `DEBUG_PROPAGATE_EXCEPTIONS = true` lets a view's exception through to the server (no 500 page, no log), as Django's.
- **`TemplateResponse`** is rendered after the middleware's `process_template_response` methods run. Until then, `resp.template_name` and `resp.context_data` can still change.

### Generic views

`TemplateView`, `RedirectView`, `ListView`, `DetailView`, `CreateView`, `UpdateView`, `DeleteView` and `FormView` are configured with keywords (`template`, `queryset`, `paginate_by`, `fields`, `success_url`, `extra_context`, `context_object_name`...). Any step can be replaced with a hook. A hook receives the `ViewCall` `v`, which holds `v.request`, the URL's `v.kwargs`, `v.object`, `v.object_list`, `v.form` and `v.model`. Inside a hook, `default_hook(name, v, args...)` runs the built-in step, like `super()`:

```julia
my_posts = ListView(Post; paginate_by = 20, login_required = true,
                    get_queryset = v -> filter(objects(Post); author = v.request.user),
                    get_context_data = (v, ctx) -> (ctx["today"] = today(); ctx))

new_post = CreateView(Post; fields = [:title, :body], login_required = true,
                      success_message = "“%(title)s” was published.",
                      form_valid = (v, form) -> (form.instance.author = v.request.user;
                                                 default_hook(:form_valid, v, form)))

contact = FormView(ContactForm; template = "contact.html", success_url = "/thanks/",
                   form_valid = (v, form) -> (send_mail("Contact", form.cleaned_data[:message], ...);
                                              default_hook(:form_valid, v, form)))
```

The hooks are `get_queryset`, `get_ordering`, `get_object`, `get_context_object_name(v, obj_or_list)`, `get_context_data(v, ctx)`, `get_template_names`, `get_success_url`, `get_initial`, `get_prefix`, `get_form_class`, `get_form_kwargs`, `get_form` (`default_hook(:get_form, v, FormType)` builds a given form), `form_valid(v, form)`, `form_invalid(v, form)`, `get_paginate_by(v, qs)`, `get_paginator(v, qs, per_page, orphans, allow_empty_first_page)` and `paginate_queryset(v, qs, page_size)` (returning `(paginator, page, objects, is_paginated)`). DeleteView deletes in its `form_valid` step, where the form is `nothing`. A DELETE request deletes too. Templates get `view` too.

The rest works as in Django:

- **Templates.** The default template is `<app_label>/<model>_list.html` (or `_detail`, `_form`, `_confirm_delete`, ...). If that doesn't exist, Juango's own `<model>_list.html` is used. `template_name_suffix` changes the suffix. `template_name_field = "template"` takes the object's own template from that field first, when it isn't empty. `content_type = "text/plain"` sets the response's type, `template_engine` (an engine, such as `LocMemTemplates(...)`) finds the template in that engine only, and `response_class = TemplateResponse` makes a response rendered at the last moment (the default is `render`).
- **Forms.** `form` (or Django's `form_class`) is the form constructor, called as `F(data; initial, prefix, files, instance)`: a `@form`, or for the model views a `modelform_factory(Model; ...)`, which can't be given with `fields`. `prefix = "x"` prefixes the form's field names.
- **Finding the object.** The object comes from the URL's `pk`, or `id`, or `pk_kwarg`. Without one, `slug` (or `slug_kwarg`) is matched against `slug_field`. With `query_pk_and_slug = true`, a pk and a slug must both match.
- **Lists.** `ordering = "-pub_date"` sorts the list. `paginate_orphans` lets the last page take a few extra items, and `paginator_class` is called as `Paginator` is. The list is also in the context as `<model>_list` (or `context_object_name`), in the archive views too; unpaginated, `paginator` and `page_obj` are `nothing`. The page number comes from a URL kwarg or the query string, named by `page_kwarg` (default `"page"`). `"last"` is the last page, and a page that doesn't exist is a 404.
- **Paginator.** Outside the generic views, `Paginator(items, per_page; orphans, allow_empty_first_page, error_messages)` works as Django's. `page(p, n)` throws `PageNotAnInteger` or `EmptyPage` (both `InvalidPage`, a 404 if a view lets one through). `get_page(p, n)` never throws: a number that isn't one gives the first page, one out of range the last. `p.page_range`, `validate_number(p, n)` and `get_elided_page_range(p, n; on_each_side = 3, on_ends = 2)` (`1 2 … 7 8 9 10 11 … 49 50`) are there too, and a page supports `pg[1]`, `length` and iteration.
- **Success URLs.** `success_url = "/posts/{id}/"` fills in the object's fields. DeleteView fills them in before deleting.
- **Methods.** A view answers only the methods it handles: GET for the list, detail, template and archive views, plus POST and PUT for the form views, and POST and DELETE for DeleteView. HEAD and OPTIONS are always answered (OPTIONS with an `Allow` header). Other methods get 405. `http_method_names` changes the set.
- **Redirects.** `RedirectView("/posts/%(id)s/")` (or `RedirectView(; url = ...)`) fills in the URL's kwargs. `RedirectView("post_detail")` (or `pattern_name = ...`) reverses a URL name with the URL's arguments. `query_string = true` keeps the query string (after the URL's own, with `&`), `preserve_request = true` redirects with 307 or 308, and no URL answers 410 Gone, logged as `Gone: <path>`. `get_redirect_url = (req, args, kwargs) -> url` finds the URL yourself, and `http_method_names` limits the methods (all are redirected by default).

Access control works on every generic view: `login_required = true`, `permission_required = "blog.change_post"` (403 when the user lacks it), and `test_func = user -> user.is_staff` (a logged-in user who fails it gets 403, an anonymous one the login page, as Django's UserPassesTestMixin). For other views, the wrappers `LoginRequiredMixin(view)`, `PermissionRequiredMixin(view, perms...)` and `UserPassesTestMixin(view, test)` do the same, with Django's AccessMixin options: `login_url`, `redirect_field_name`, `raise_exception` and `permission_denied_message`. `success_message` (the SuccessMessageMixin) takes `%(field)s` placeholders from the cleaned data.

Date-based archives take a `date_field`:

```julia
A(view; kw...) = view(Post; date_field = :published, kw...)
path("archive/", A(ArchiveIndexView)),                         # latest, date_list (years)
path("archive/<int:year>/", A(YearArchiveView)),               # year, date_list (months), next_year, previous_year
path("archive/<int:year>/<int:month>/", A(MonthArchiveView)),  # month, object_list, date_list (days), next_month...
path("archive/<int:year>/<int:month>/<int:day>/", A(DayArchiveView)),
path("archive/<int:year>/<int:month>/<int:day>/<slug:slug>/", A(DateDetailView)),
path("archive/week/<int:year>/<int:week>/", A(WeekArchiveView)),  # week (its first day), object_list; week_format = "%U" | "%W" | "%V" (with year_format = "%G")
path("archive/today/", A(TodayArchiveView)),                    # DayArchiveView for today
```

Future-dated objects are left out unless `allow_future = true`. An empty period is a 404 unless `allow_empty = true`. With `allow_empty`, the next and previous links point to the adjacent periods, as Django's. Without it, they point to the nearest periods that have objects. YearArchiveView lists its objects only with `make_object_list = true`. DayArchiveView also gives `next_month` and `previous_month`. The month in the URL may be a number or Django's `jan`, `feb`, ...; `month_format = "%m"` or `"%b"` allows only one of them. `year_format = "%y"` takes a two-digit year, and `"%G"` the ISO year, which `week_format = "%V"` needs, as Django's (`day_format` is `"%d"`). `date_list_period = "month"` (or `"year"`, `"week"`, `"day"`) changes what `date_list` holds: years in ArchiveIndexView (newest first), months in YearArchiveView and days in MonthArchiveView by default. The default templates are `<app_label>/<model>_archive.html`, `_archive_year`, `_archive_month`, `_archive_day` and `_detail`. With USE_TZ, days are counted in the current time zone.

### Filtering lists: FilterSet

Filters for a list page from its GET parameters, in the manner of django-filter:

```julia
function posts(req)
    fs = FilterSet(Post, [
        :title   => CharFilter(lookup = "icontains"),
        :status  => ChoiceFilter(),                                       # the model field's choices
        :author  => ModelChoiceFilter(r -> filter(Author; team = r.user.team)),   # choices for this request
        :tags    => ModelMultipleChoiceFilter(objects(Tag)),              # any of them (made distinct)
        :created => DateFromToRangeFilter(),                              # ?created_after=...&created_before=...
        :draft   => IsNullFilter(field_name = :published_at),
        :q       => CharFilter(method = (qs, name, v) -> filter(qs, Q(title__icontains = v) | Q(body__icontains = v))),
        :o       => OrderingFilter([:created, :title, "author__name" => "author"]),    # ?o=-created,title
    ]; data = req.GET, request = req)
    render(req, "posts.html", Dict("filter" => fs, "page_obj" => get_page(Paginator(fs.qs, 20), get(req.GET, "page", "1"))))
end
```

```
<form method="get">{{ filter.form.title.label_tag }} {{ filter.form.title }} {{ filter.form.title.errors }} ...</form>
{% for post in page_obj %}...{% endfor %}
<a href="{% querystring page=page_obj.next_page_number %}">next</a>      {# keeps the filters #}
```

- **Filters:** `CharFilter`, `NumberFilter`, `BooleanFilter` (yes/no/either), `UUIDFilter`, `ChoiceFilter`/`TypedChoiceFilter`, `MultipleChoiceFilter`/`TypedMultipleChoiceFilter` (`conjoined = true`: every value), `AllValuesFilter`/`AllValuesMultipleFilter` (the field's values in the table), `ModelChoiceFilter`, `ModelMultipleChoiceFilter`, `DateFilter`, `DateTimeFilter`, `IsoDateTimeFilter`, `TimeFilter`, `DurationFilter`, `DateRangeFilter` (today, yesterday, past 7 days, this month, this year; your own `choices` and `filters`), `DateFromToRangeFilter`, `DateTimeFromToRangeFilter`, `IsoDateTimeFromToRangeFilter`, `TimeRangeFilter` (`_after`/`_before`), `RangeFilter` (`NumberRangeFilter`, `_min`/`_max`), `NumericRangeFilter` (range fields) (a range filter is one form field of two inputs, as django-filter's: `form.cleaned_data[:price]` is `(start = 5.0, stop = nothing)`, a bad input its error, and a `method` gets that value), `BaseInFilter(NumberFilter())`/`BaseRangeFilter(...)`/`BaseCSVFilter(...)` (comma-separated values, each cleaned as the base filter's), `LookupChoiceFilter` (`?price=10&price_lookup=gt`), `IsNullFilter` and `OrderingFilter`. Each takes `field_name` (a path such as `"author__name"`; the filter's name by default), `lookup` (or `lookup_expr`: any lookup `filter` takes; `in` on a `CharFilter` splits commas), `exclude`, `distinct`, `label`, `method`, `required`, `widget`, `help_text` and `form_field`; the choice filters `null_label`/`null_value` (a choice for "no value", `field__isnull`) and `empty_label`.
- **Labels:** as django-filter's, the field's verbose name and the lookup's words: `NumberFilter(field_name = :price, lookup = "gt")` is "Price is greater than", with `exclude` "Exclude price is greater than" (`label_for_filter(model, field, lookup)`). A filter of no model field is labelled from its name.
- **From model fields:** `FilterSet(Post; fields = [:status, :author], data = req.GET)`, with lookups `fields = Dict(:views => ["gte", "lte"])` (named `views__gte` ...), or `fields = "__all__"` less `exclude`. Declared filters take the place of generated ones of the same name. `in` and `range` lookups make comma-separated filters (`?views__in=1,2`). `filter_overrides = Dict(:json => (filter_class = CharFilter, extra = f -> (lookup = "icontains",)))` picks the filter for a kind of field; a field no filter knows throws, unless `unknown_field_behavior = :warn` or `:ignore`. `form = (clean = f -> ..., name = "SearchForm")` passes options to the form (or a function `(fields; data, prefix) -> Form`). `filterset_factory(Post; fields = [:title])` makes a FilterSet maker: `F(req.GET; queryset, request)`.
- **Results:** `fs.qs` is the filtered queryset, to chain, paginate or count; `fs.form` is the bound form, `is_valid(fs)` and `fs.errors` its own. An empty value leaves its filter out, and so does an invalid one, whose field shows the error, so a stale or mistyped URL still lists results. A date range on a datetime field includes the whole of the last day.
- **Widgets:** `LinkWidget` (the choices as links keeping the query string), `BooleanWidget`, `CSVWidget`, `RangeWidget`, `DateRangeWidget`, `LookupChoiceWidget` and `SuffixedMultiWidget` (parts named `<name>_<suffix>`).
- **Settings:** `FILTERS_DEFAULT_LOOKUP_EXPR`, `FILTERS_EMPTY_CHOICE_LABEL` (`"---------"`), `FILTERS_NULL_CHOICE_LABEL`, `FILTERS_NULL_CHOICE_VALUE` (`"null"`), `FILTERS_DISABLE_HELP_TEXT` and `FILTERS_VERBOSE_LOOKUPS`.
- **FilterView:** `FilterView(Post; filterset_fields = [:status], paginate_by = 20)` (or `filterset_class`: filters, a `filterset_factory(...)` or `(data; queryset, request) -> FilterSet`) is a ListView of what the filters find; the template (`<app>/post_filter.html`) gets `filter` too. With no query string the filters are unbound; an invalid form lists nothing unless `strict = false`.

### Tables

`using Juango.Tables` gives django-tables2's tables. They take a model, a queryset or a list of
rows, and have sortable headers, pagination, footers and CSV/XLSX export:

```julia
using Juango.Tables

function article_list(req)
    table = Table(filter(Article; published = true), req;
                  columns = [:title => LinkColumn(),                                # to get_absolute_url
                             :author => Column(accessor = "author__name", order_by = "author__name"),
                             :views => Column(footer = t -> sum(a.views for a in t.data)),
                             :published => BooleanColumn(),
                             :created => DateTimeColumn(format = "Y-m-d H:i"),
                             :edit => TemplateColumn("<a href=\"{% url 'edit' record.id %}\">Edit</a>")],
                  order_by = "-created", per_page = 25)
    r = export_response(table)                     # ?_export=csv or ?_export=xlsx: the whole table
    r === nothing || return r
    render(req, "articles.html", Dict("table" => table))    # {% render_table table %}
end
```

CSV exports (here and the admin's `export_csv`) prefix text starting with `=`, `+`, `-` or `@` with `'`, so a value like `=HYPERLINK(...)` opens in a spreadsheet as text, not as a live formula (`export_response(t; csv_formulas = true)` turns that off; `csv_field(v)` does it for your own CSV).

- **Sorting:** clicking a header sorts by it (`?sort=views`, again for `-views`), keeping the page's other parameters (the page number too, as django-tables2's). Querysets sort in the database, other rows in Julia.
- **Columns:** `columns = nothing` takes the model's fields. `exclude` and `sequence = [:title, :..., :edit]` change the set and order.
- **Column options:** `label`, `accessor` (a path such as `"author__name"`), `order_by`/`orderable`, `linkify`, `default` for empty values, `render = (value, record) -> html`, `value = (value, record) -> export value`, `footer`, and `attrs = Dict("th" => ..., "td" => ...)`.
- **Column options (more):** `localize = true` (numbers and dates in the language's format), `initial_sort_descending = true` (the first click sorts descending), `order = (qs, is_descending) -> (qs, true)` (django-tables2's `order_<column>`: your own sort), `exclude_from_export`, `visible`.
- **Column types:** `BooleanColumn`, `DateColumn`/`DateTimeColumn`, `TemplateColumn`, `LinkColumn`, `CheckBoxColumn`, `ManyToManyColumn`, `EmailColumn`, `URLColumn`, `FileColumn` (a stored file: its name, classed `exists`/`missing`, linked to its URL) and `JSONColumn` (indented JSON in a `<pre>`). A model's fields get theirs (django-tables2's `Column.from_field`), with `columns = nothing` or named alone (`columns = [:active]`): booleans `BooleanColumn`, dates `DateColumn`, date-times `DateTimeColumn`, email addresses `EmailColumn`, URLs `URLColumn`, files `FileColumn` and JSON `JSONColumn`.
- **More columns, fewer:** `extra_columns = [:score => Column()]` adds (or replaces) columns after the others; `hide_column!(table, :email)` and `show_column!` change them at run time.
- **Pagination:** `per_page` rows (or `?per_page=` from the query string), `paginate = false` for every row, `paginator_class = LazyPaginator` to never count the rows (it reads a row past the page to know if another follows). `page_field`, `order_by_field` and `per_page_field` rename the parameters (`"page"`, `"sort"`, `"per_page"`).
- **Pinned rows:** `pinned_rows_top = t -> rows` and `pinned_rows_bottom` (for totals) are shown on every page, unsorted, with class `pinned-row` and `pinned_row_attrs`.
- **Look:** tables are rendered by django-tables2's templates (Juango ships them): `theme = :bootstrap5` (`:bootstrap`, `:bootstrap4`, the `_responsive` forms, `:semantic`; or django-tables2's template names, `template_name = "django_tables2/bootstrap5.html"`; the `DJANGO_TABLES2_TEMPLATE` setting is the default, a theme or a template of your own, `DJANGO_TABLES2_TABLE_ATTRS` the attributes, none by default as django-tables2's: a theme's template gives its class). `show_header = false`, `show_footer = false`. The templates have django-tables2's blocks (`table-wrapper`, `table`, `table.thead`, `table.tbody`, `table.tbody.row`, `table.tbody.empty_text`, `table.tfoot`, `pagination`, `pagination.previous`, `pagination.range`, `pagination.next`): `{% extends "django_tables2/bootstrap5.html" %}{% block table.thead %}...{% endblock %}` changes one part, and a `django_tables2/table.html` (or another) in your templates replaces Juango's. `{% load django_tables2 %}` gives their tags: `{% render_table table %}` (or `{% render_table table "template.html" %}`, or a queryset), `{% querystring_replace key=value without key %}`, `{% render_attrs attrs class="x" %}`, `{% export_url "csv" %}` and the `table_page_range` filter (`DJANGO_TABLES2_PAGE_RANGE` pages). Upstream django-tables2 has no Bulma or Tailwind templates, so neither does Juango: extend `table.html` for those.
- **Your own template:** `template_name` renders a table with your template (context `table`): `table.columns` (each with `header`, `orderable`, `order_by_alias.next`, `order_url`, `attrs` (`attrs.th.as_html`, `attrs.td.as_html`, `attrs.tf.as_html`), `footer`, `localize`), `table.attrs` (`{% render_attrs table.attrs %}`, `table.attrs.thead.as_html`), `table.paginated_rows` (each with `cells`, `items` as `(column, cell)` pairs, `record`, `attrs`, `is_pinned`), `table.page`, `table.paginator`, `table.has_footer`, `table.prefixed_page_field`, `prefixed_order_by_field`, `prefixed_per_page_field`. `{% export_url "csv" %}` is the page's URL asking for an export (the view's `export_trigger_param`, else `_export`).
- **Several tables on a page:** `prefix = "t1-"` keeps their parameters apart.
- **Views:** `SingleTableView(Article; table_options = (columns = [:title, :views],), paginate_by = 20)` (or `table_class = (data, req) -> Table(...)`, `table_data`, `table_pagination = false` or `(per_page = 10, paginator_class = LazyPaginator)`) puts the table in the context as `table`; with `export_formats = [:csv, :xlsx]` (and `export_name`, `export_trigger_param`) `?_export=csv` downloads it, as django-tables2's ExportMixin. `MultiTableView(; tables = [req -> Table(...), ...], template = "...")` gives several as `tables`, prefixed `table_0-`, `table_1-` ... (`table_prefix`).

`XlsxResponse(rows; filename = "report.xlsx")` and `write_xlsx(path, rows)` write a spreadsheet
of values (through XLSX.jl). Numbers, booleans, dates and datetimes become real Excel
values, and the first row is a bold header. `read_xlsx(bytes; sheet = 1)` reads one back with XLSX.jl: date
cells come back as `Date`, or `DateTime` to the second (XLSX.jl rounds a date-time cell to the second, as Excel
shows it).

### Importing and exporting rows (django-import-export)

Reference data often lives in spreadsheets that staff maintain. A resource says how a model's rows map to columns:

```julia
r = ModelResource(Sample; fields = [:code, :name, :plate, :volume], import_id_fields = [:code],
                  fk = Dict(:plate => :label), headers = Dict(:volume => "Volume (µl)"))
export_data(r, filter(Sample; plate__project = p); format = :xlsx)     # bytes: :csv, :tsv, :xlsx, :xls, :ods, :json, :yaml or :html
export_download(r, qs; format = :csv)                                  # an attachment, from a view
res = import_data(r, read(path); format = :xlsx)                        # a dry run: nothing is kept
res.totals                                                              # :new, :update, :skip, :delete, :invalid
has_errors(res) || import_data(r, read(path); format = :xlsx, dry_run = false)
```

- **Matching:** a row matches its existing record by `import_id_fields` (the id by default; a natural key such as a code is usually better for spreadsheets). Columns match by header, field name or label, ignoring case; others are listed in `res.ignored_columns`.
- **Values** go through the field's form conversion, and with `clean_model_instances = true` the model's validation (`full_clean`) too. Foreign keys and many-to-many fields are given by id, or by a field of the related model (`fk`), a many-to-many as a comma-separated list. Excel dates are converted.
- **One transaction:** a dry run, or any invalid row, keeps nothing. Each `res.rows` entry has the row's line, what happened, the changed fields (old and new) and the errors.
- **Columns of their own:** `ResourceField(:plate__project__name; column_name = "Project")` among the `fields` (a path through relations, exported only; a plain `:plate__name` does the same), `ResourceField(name = :label, dehydrate = s -> ...)` (a computed column), `default` (for `nothing` on export, a blank cell on import) and `readonly`; `dehydrate = Dict(:volume => s -> ...)` is django-import-export's `dehydrate_<field>`.
- **Hooks**, django-import-export's `Resource` methods, as keyword arguments: `before_import(rows; dry_run)`, `after_import(rows, result; ...)`, `before_import_row(row; row_number, ...)` (`row` is a `Dict` of header => cell, and may be changed), `after_import_row(row, row_result; ...)`, `skip_row(obj, original, row, errors) -> Bool`, `for_delete(row, obj) -> Bool`, `before_save_instance(obj, row; ...)`, `after_save_instance`, `before_delete_instance`, `after_delete_instance`, `filter_export(qs) -> qs`, `before_export(qs)` and `after_export(qs, rows)`.
- **Options:** `skip_unchanged` (default true), `delete_column = "Delete"` (true values delete the row's record), `before_save = (obj, row) -> ...`, `use_bulk` (with `batch_size`, default 1000: `bulk_create`/`bulk_update`/one delete per batch, no signals or many-to-many values), `skip_diff`, `report_skipped` (default true), `store_instance` (`row.instance`), `use_transactions` (default the `IMPORT_EXPORT_USE_TRANSACTIONS` setting, true; false keeps the valid rows of a real import, and a dry run saves nothing), `clean_model_instances` (default false, django-import-export's: true runs the model's validation, so a row it refuses is invalid rather than a database error), `chunk_size` (export; `IMPORT_EXPORT_CHUNK_SIZE`, 100) and `use_natural_foreign_keys`. An exception in a row makes it an `:error` row (and rolls the import back); `import_data(...; raise_errors = true)` raises it instead.
- **CSV exports** are protected against formula injection (`csv_field`), and imports undo that protection, so an export round-trips. `parse_csv`, `read_xlsx` (XLSX.jl), `read_xls` and `read_ods` are there for other uses, and `xls_bytes(rows)` writes an Excel 97-2003 file (XLS, django-import-export's xlrd/xlwt format, in pure Julia: offered by the admin when `IMPORT_EXPORT_FORMATS` lists it). A spreadsheet's empty rows are imported as rows (to be refused or skipped) unless `IMPORT_EXPORT_IMPORT_IGNORE_BLANK_LINES = true`; a CSV's empty lines aren't rows.
- **Rows that aren't a model's:** `Resource(; fields = [:sku, ResourceField(:qty; column_name = "Quantity")], get_queryset = () -> rows, get_instance = (vals, row) -> ..., save_instance = (obj, is_create, row; dry_run) -> ...)` (django-import-export's `Resource`) exports `Dict`s, `NamedTuple`s or structs (`export_data(r, rows)`, or `get_queryset`'s), and imports through your functions (`init_instance(row)`, default a `Dict`; `delete_instance`), with the hooks and options of a `ModelResource`.

In the admin, `Admin.register!(Sample; import_export = r)` (or `true` for every field, or several resources, which the pages let you choose between by their `name`) adds Import and Export buttons to the change list. Importing shows a dry run first, row by row, with a button to confirm it; it needs the add and change permissions, and logs each row it keeps in the admin's history. Exporting lets you pick the format and the columns; `export_action = true` adds an "Export selected" action. The settings are django-import-export's: `IMPORT_EXPORT_FORMATS`, `IMPORT_EXPORT_IMPORT_FORMATS` and `IMPORT_EXPORT_EXPORT_FORMATS` (`[:csv, :xlsx]`), `IMPORT_EXPORT_IMPORT_PERMISSION_CODE` and `IMPORT_EXPORT_EXPORT_PERMISSION_CODE` (`"import"`: the permission `<app>.import_<model>`), `IMPORT_EXPORT_SKIP_ADMIN_LOG`, `IMPORT_EXPORT_SKIP_ADMIN_CONFIRM`, `IMPORT_EXPORT_SKIP_ADMIN_EXPORT_UI` and `IMPORT_EXPORT_SKIP_ADMIN_ACTION_EXPORT_UI`.

From the command line, `export csv shop.Sample > samples.csv` and `import shop.Sample samples.csv [--noinput] [--dry-run] [--format csv] [--raise-errors] [--encoding cp1252]` use the admin's resource for the model (else every field), or one registered with `register_resource!("samples", r)`. `--encoding` takes Python's names: utf-8 (the default), utf-8-sig, utf-16, utf-32 (and their -le/-be), ascii, latin-1, iso-8859-2, iso-8859-15, cp1250 to cp1254, cp1257, koi8-r, mac-roman, cp437 and cp850.

### APIs: JuangoREST

The typed API (django-ninja's idea: a handler's argument types validate the input and produce OpenAPI docs) and Django REST framework's serializers, viewsets, permissions, pagination, throttling, versioning and token authentication are a separate package, **JuangoREST**, in [`lib/JuangoREST`](lib/JuangoREST/README.md), so projects without an API don't load them:

```julia
using Juango, JuangoREST
api = API(title = "Lab API")
add_viewset!(api, "samples", ModelViewSet(Sample; serializer = ModelSerializer(Sample; fields = :__all__)))
urlpatterns = [path("api/", api_urls(api))]
```

### Debug toolbar

`DebugToolbarMiddleware` shows each page's SQL, templates and timings in a panel in the
corner of the page, like django-debug-toolbar. It's for finding N+1 queries in development:
queries that differ only in their parameters are grouped as "similar", repeated ones are
marked as duplicates, and each query says where it came from (your function and line, and
the template it ran in).

```julia
configure!(DEBUG = true, INTERNAL_IPS = ["127.0.0.1", "::1"],
           MIDDLEWARE = [DebugToolbarMiddleware, Juango.default_settings()[:MIDDLEWARE]...])
```

Put it first, so the queries of the other middleware (sessions, authentication) count too, but
after `GZipMiddleware` and `ContentSecurityPolicyMiddleware` if you use them. Only clients in
`INTERNAL_IPS` see it, and only while `DEBUG` is on. `DEBUG_TOOLBAR_SHOW = req -> ...` decides
for itself instead.

- **Panels:** versions (Julia and the loaded packages), timing (total, SQL, GC and
  allocation), settings (secrets masked), request (view, URL name, GET/POST, cookie names,
  session, headers), SQL, static files used, templates (each render, include and extends,
  with the context), alerts (a form with a file input but no `enctype="multipart/form-data"`),
  cache calls (hits and misses), signals and their receivers, tasks enqueued, and response
  headers. Two more are off by default: intercepting redirects (a page with the toolbar and
  a link instead of the redirect) and profiling (with `using Profile` in your project).
- **SQL:** statements with parameters, duration, database alias and stack. Each SELECT has
  Sel, Expl and Prof links to run it again, `EXPLAIN` it, or `EXPLAIN ANALYZE` it
  (PostgreSQL and MySQL). Queries slower than `SQL_WARNING_THRESHOLD` ms (500) are flagged.
- **Choosing panels:** `DEBUG_TOOLBAR_PANELS` lists them, as types (`SQLPanel`,
  `TemplatesPanel`, ...) or django-debug-toolbar's dotted names. A third-party panel
  subtypes `DebugPanel` and defines `panel_title`, `panel_content(io, p, req, rec)` and
  optionally `panel_nav_subtitle` and `panel_generate_stats!`. A browser turns a panel on
  or off with a `jdt<PanelName>` cookie (`on`/`off`).
- **Options:** `DEBUG_TOOLBAR_CONFIG` takes django-debug-toolbar's options:
  - `DISABLE_PANELS`, `SHOW_COLLAPSED` and `RENDER_PANELS`. With `RENDER_PANELS = false`,
    the page carries only links to the history page.
  - `SKIP_TEMPLATE_PREFIXES`, `SHOW_TEMPLATE_CONTEXT` and `HIDE_IN_STACKTRACES` (paths or
    module names left out of query stacks).
  - `EXTRA_SIGNALS`, `OBSERVE_REQUEST_CALLBACK(req)` (false: not kept in the history),
    `UPDATE_ON_FETCH` (the toolbar links to the latest `fetch()` it recorded),
    `SQL_WARNING_THRESHOLD` and `PRETTIFY_SQL`.
- **`manage.jl debugsqlshell`:** the shell, printing each statement it runs with its time.
- **Lazy values stay lazy:** querysets, the lazy user and the other context processors'
  values are shown by type, so the panel never runs a query of its own.
- **Responses without `</body>`:** htmx partials, JSON and other non-HTML responses are
  recorded but left unchanged. Their `X-Juango-Debug` header links to the request's page
  under `/__debug__/` (`DEBUG_TOOLBAR_PREFIX`), which also lists the last 25 requests
  (`DEBUG_TOOLBAR_HISTORY`).
- **Cost:** a backtrace per query; `DEBUG_TOOLBAR_STACKTRACES = false` turns it off.
- **Development only:** it keeps recent requests, with their parameters and session values,
  in memory. Leave it out of production settings.

### Streaming, server-sent events and WebSockets

A streaming response sends its body while it is produced, so it never has to sit in memory whole.

```julia
export_csv(req) = StreamingHttpResponse(content_type = "text/csv") do io
    for p in objects(Post)                      # each write goes out as a chunk
        println(io, p.id, ",", p.title)
    end
end
report(req; name) = FileResponse(joinpath("reports", name); as_attachment = true)   # 64 KiB at a time

ticker(req) = EventStreamResponse() do io       # text/event-stream, not buffered by proxies
    for i in 1:10
        write(io, sse_event(Dict("n" => i); event = "tick", id = i))
        sleep(1)
    end
end

chat = websocket() do ws, req                   # sessions and req.user are loaded as usual
    for msg in ws                               # String for text frames, Vector{UInt8} for binary
        ws_send(ws, "$(req.user.username): $msg")
    end
end
room(ws, req; name) = ws_send(ws, "welcome to $name")          # URL parameters arrive as keywords

urlpatterns = [path("posts.csv", export_csv), path("reports/<str:name>", report), path("ticks/", ticker),
               path("ws/chat/", login_required(chat)), path("ws/room/<slug:name>/", websocket(room))]
```

`StreamingHttpResponse` also takes any iterable of strings or bytes (a generator, a `Channel`). The body is produced in the view's language and time zone. The test client reads streams to the end when you call `text(resp)`, and `is_streaming(resp)` tells you if it hasn't yet. Streaming responses are never cached.

A WebSocket handshake goes through the middleware like any request, so `login_required` and friends can refuse it. The browser's `Origin` must be the site itself or listed in `CSRF_TRUSTED_ORIGINS`, so other sites can't open sockets with a visitor's cookies. A plain GET to a WebSocket URL gets 426 Upgrade Required. Pass `websocket(handler; subprotocols = ["chat.v1"])` to negotiate a subprotocol.

**Concurrency.** `runserver` handles each connection in its own task, so a slow view, a sleeping event stream or an open WebSocket doesn't hold up other requests. Database queries on PostgreSQL wait cooperatively, so other tasks run meanwhile, and each task gets its own pooled connection (see Database backends). Connections are served on Julia's interactive thread pool and views run on the default pool, so start Julia with an interactive thread as well as worker threads (`julia --threads=auto,1 manage.jl runserver`): then views run in parallel on all cores and a busy view never stalls the server. The shared caches (templates, URL reversing, content types, translations and cache backends) are protected by locks. A view can start its own work with `Threads.@spawn`, and the spawned task takes its own database connection.

### Templates

This is the Django template language. The tags:

- `if/elif/else` (with `and or not in == != < > <= >= is`) and `for … empty` (with `forloop.*` and `reversed`)
- `extends`/`block` (with `block.super`) and `include … with … only` (the name may be a variable). As Django's, a
  template can extend another of its own name (a project's `admin/base_site.html` doing `{% extends "admin/base_site.html" %}`
  gets the next one in the template directories, not itself), and `"./x.html"` / `"../x.html"` are relative to the
  template the tag is in.
- `with`, `url … as`, `csrf_token`, `static`, `cycle`/`resetcycle`, `firstof`, `now`, `comment`, `verbatim`, `spaceless`, `autoescape`
- `ifchanged`, `regroup … by … as`, `widthratio`, `templatetag`, `filter`, `lorem` and `debug`
- `querystring` (the request's query string with changes: `{% querystring page=2 sort=None %}`)
- `partialdef`/`partial`, plus the translation, time zone and cache tags

Partials are named fragments. Use them in place, or render one alone with `render(req, "page.html#row", ctx)` or `{% include "page.html#row" %}`, which suits htmx-style updates:

```
{% partialdef row %}<tr><td>{{ item.name }}</td></tr>{% endpartialdef %}
{% for item in items %}{% partial row %}{% endfor %}
```

**Components** are reusable pieces with parameters and slots (django-components and django-cotton's idea), better than `{% include %}` with arguments: a template `components/card.html`, its parameters declared with `{% props %}` (unknown or missing ones are errors naming them), slots filled by the page:

```
{# templates/components/card.html #}
{% props title size="md" %}
<div class="card card-{{ size }}"><h3>{{ title }}</h3>{% slot %}{% endslot %}
  {% if slots.footer %}<footer>{% slot "footer" %}{% endslot %}</footer>{% endif %}</div>

{% component "card" title=post.title %}
  {{ post.summary }}
  {% fill "footer" %}<a href="{{ post.get_absolute_url }}">Read more</a>{% endfill %}
{% endcomponent %}
{% component "badge" text="new" / %}
```

A component sees only its parameters, its slots and `request`, `user`, `csrf_token` and `perms`; the contents of a `{% fill %}` render with the page's variables. `component!("chart"; params = [:series, :height => 300], context = (p, req) -> Dict("svg" => draw(p["series"])))` declares one with Julia code computing extra context. Component templates are ordinary templates, so `{% partialdef %}` and htmx partials work inside them.

There are over 60 filters. Among them:

- dates and times: `date time timesince timeuntil`
- text: `default join length truncatechars truncatewords truncatechars_html truncatewords_html wordwrap center ljust rjust`
- HTML: `linebreaks urlize urlizetrunc striptags unordered_list json_script safe escape escapejs`
- lists and numbers: `dictsort slice pluralize add yesno slugify floatformat filesizeformat stringformat get_digit phone2numeric`

Add your own with `register_filter!("name", (value, arg) -> ...)`.

**Tag libraries** work like Django's `@register.simple_tag` and `@register.inclusion_tag`. Templates load them with `{% load name %}`:

```julia
lib = TagLibrary("shop")
price(amount; currency = "€") = "$currency$(round(amount; digits = 2))"
simple_tag!(price, lib, "price")                       # {% price item.cost currency="£" %}, {% price 3 as p %}
inclusion_tag!(lib, "cart", "shop/cart.html"; takes_context = true) do ctx
    Dict("items" => ctx["cart"].items)                 # {% cart %} renders shop/cart.html with this
end
filter!((v, _) -> round(Int, 100v), lib, "cents")      # {% load shop %}{{ x|cents }}
card(content; title = "") = format_html("<section><h2>{}</h2>{}</section>", title, content)
simple_block_tag!(card, lib, "card")                   # {% card title="Hi" %}...{% endcard %} (Django 5.2's simple_block_tag)
```

`simple_block_tag!(f, lib, name; takes_context, end_name)` gets the rendered content between the tags as its first
argument (after the context with `takes_context = true`), and its closing tag is `end<name>` unless `end_name` says otherwise.

`{% load price cents from shop %}` loads single tags or filters. As in Django, `{% load %}` applies to the template it's in, not to the templates it includes or extends. `tag!(lib, name, (parser, token) -> node)` adds a full custom tag, and so does `register_tag!` for every template.

Output is HTML-escaped unless you mark it safe (`mark_safe`, `|safe`). A syntax error names the template file and line, and in DEBUG the error page shows the lines around it.

#### Building HTML, unknown variables and other engines

```julia
format_html("<a href=\"{}\">{}</a>", url, title)                   # arguments are escaped unless already safe
format_html_join("\n", "<li>{}: {}</li>", [(k, v) for (k, v) in pairs(d)])

configure!(TEMPLATE_STRING_IF_INVALID = "MISSING(%s)")             # debugging: unknown variables show up

using Mustache                                                    # a second template engine
configure!(TEMPLATES = [Juango.JuangoTemplates(), Juango.MustacheTemplates(dirs = ["mustache"])])
render(req, "emails/welcome.mustache", Dict("name" => user.username))
```

- **Engines.** `TEMPLATES` lists the engines to search, in order, and the first one that finds the name renders it. `JuangoTemplates(; dirs, app_dirs)` is Juango's own language, and the default uses `TEMPLATE_DIRS`. `MustacheTemplates(; dirs, extension = ".mustache")` uses Mustache.jl once you load it. Context processors work in both. A template from one engine, `get_template(engine, name)` or `from_string(engine, src)`, renders with that engine's options and finds its `{% extends %}`, `{% include %}` and inclusion-tag templates in that engine too, as Django's.
- **Your own engine.** Give its type a method `Juango.engine_template(engine, name, tried)` that returns a template or `nothing`. Its templates need a `name` and `render(t, context; request)`.

#### HTML from users: sanitize_html

When users write HTML (a rich-text editor, an import from Word), show it through an allow-list sanitiser, as Python's bleach or nh3:

```julia
sanitize_html(doc.body)                                          # SafeString: rich-text tags, safe links, no scripts
sanitize_html(s; tags = ["p", "b", "i", "a"], attributes = Dict("a" => ["href"]), protocols = ["https"])
sanitize_html(s; attributes = Dict("span" => ["style"]), css_properties = ["color", "font-weight"])
```
```django
{{ doc.body|sanitize }}
```

Disallowed tags are taken out and their text kept, and `script` and `style` (`clean_content_tags`) go with everything in them. Attributes are allowed per tag (`"*"` for every tag). URL attributes keep only the allowed schemes (`http`, `https`, `mailto` by default) or relative URLs. `style` keeps only the listed CSS properties, and nothing with `url(...)`. Links get `rel="noopener noreferrer"` (`link_rel`), and `attribute_filter(tag, name, value)` can rewrite or drop each attribute. The output is written again from the parse, so it's escaped and well formed: open tags are closed, stray end tags dropped, and `<li>a<li>b` closed as a browser would.

#### Word documents as HTML: docx_to_html

For "import from Word" pages, `docx_to_html` reads a .docx into simple, semantic HTML, as Python's mammoth:

```julia
r = docx_to_html(read(req.FILES["doc"]))                 # (html = SafeString, messages = [...])
r = docx_to_html(data; style_map = Dict("Code Block" => "pre"),
                 images = (bytes, content_type, name) -> save_picture(bytes, name))   # returns each picture's URL
```

You get paragraphs, headings (Heading 1-6, Title and Subtitle, by style name), bulleted and numbered lists nested by level, bold, italic, underline, strikethrough, superscript and subscript, line breaks, links (unsafe schemes dropped), tables with merged cells, and pictures with their alt text (inline as data URIs by default, or `images = nothing`). Tracked deletions are left out, and so are fonts, colours and sizes. The document's XML is read by libxml2 (EzXML.jl), and the zip by ZipArchives.jl, each part's size capped. A paragraph style it doesn't know becomes `<p>`, with a note in `messages`. Text is escaped. Store the HTML as it is, or pass it through `sanitize_html` with your own allow-list.

#### Printable pages as PDF: html_to_pdf and PDFResponse

Julia has no HTML/CSS-to-PDF renderer, so, as django-weasyprint and django-wkhtmltopdf do, Juango runs one
that's installed: WeasyPrint, headless Chromium (or Chrome) or wkhtmltopdf. `PDF_ENGINE` (default `:auto`, the
first one found) picks it: an engine's name, a path, `engine => path`, or a function `html -> bytes`.

```julia
label(req; id) = PDFResponse(req, "plates/label.html", Dict("plate" => get(Plate; id = id));
                             filename = "plate-$id.pdf", page_size = "62mm 29mm", margin = "2mm")
report(req) = PDFResponse(req, "report.html", ctx; as_attachment = true, page_size = "A4", landscape = true)
bytes = html_to_pdf("<h1>Setup sheet</h1>"; base_url = "file:///srv/site/static/")
```

`page_size`, `landscape` and `margin` become an `@page` rule (a stylesheet can set its own). A page rendered
from a template has no address, so give relative links a `base_url` (`build_absolute_uri(req, "/")`), or
inline the CSS and images. The renderer fetches what the page links to: pass user HTML through
`sanitize_html` first. It's killed after `PDF_TIMEOUT` seconds (60), and a failure raises `PDFError` with its
message.

#### humanize

`{% load humanize %}` adds `intcomma` (`1,234,567`; as Django's, in the active language's formats, so `1.234.567,5` in German, or for a language without locale formats the `THOUSAND_SEPARATOR`, `NUMBER_GROUPING` and `DECIMAL_SEPARATOR` settings), `intword` (`1.2 million`), `apnumber` (`four`), `ordinal` (`22nd`), `naturalday` (`today`, `yesterday`, `tomorrow`, else the date) and `naturaltime` (`3 minutes ago`, `an hour from now`).

#### htmx

[htmx](https://htmx.org) comes with Juango, much as django-htmx adds it to Django. Put
`{% htmx_script %}` in your base template's `<head>`: it loads htmx from Juango's static files
(`juango/htmx.min.js`, version 2.0.10), sends the CSRF token with every htmx request, and makes
htmx swap in 422 responses (see forms below). As django-htmx's, `{% htmx_script version=4 %}` loads htmx 4
(`juango/htmx-4.min.js`, which swaps 422 responses itself), `minified=False` the readable file, and
`extensions="hx-sse, hx-head"` the extensions vendored with it (`hx-head`, `hx-preload`, `hx-sse` and `hx-ws`
for both versions; `htmx-2-compat`, `hx-browser-indicator`, `hx-download`, `hx-optimistic`, `hx-prompt`,
`hx-ptag`, `hx-targets` and `hx-upsert` for 4; `"htmax"` alone is htmx 4's bundle). With `DEBUG` it adds
`{% django_htmx_script %}`, which shows the error page when an htmx request gets a 400, 403, 404 or 500. The example blog has active search, infinite
scroll and editing a title in place.

```julia
function post_list(req)
    qs = filter(Post; title__icontains = get(req.GET, "q", ""))
    render(req, "posts.html", Dict("posts" => page(Paginator(qs, 10), get(req.GET, "page", "1")));
           htmx_partial = "results")    # {% partialdef results %} for htmx, the whole page otherwise
end

function edit_title(req; id)
    post = get_object_or_404(Post; id = id)
    form = ModelForm(Post; data = req.method == "POST" ? req.POST : nothing, instance = post, fields = [:title])
    if req.method == "POST" && is_valid(form)
        save!(form)
        message!(req, :success, "Saved.")                       # sent as an out-of-band swap
        return hx_trigger(render(req, "post.html#title", Dict("post" => post)), "post-saved")
    end
    render(req, "post.html#title_form", Dict("post" => post, "form" => form); status = form_status(form))
end
```

- **The request:** `is_htmx(req)` says whether htmx sent it (`boosted = false` leaves out `hx-boost` requests and history restores, which want whole pages). `req.htmx` has the details: `boosted`, `target`, `trigger`, `trigger_name`, `current_url`, `current_url_abs_path`, `history_restore_request` and `prompt`; htmx 4's `request_type` (`"partial"` or `"full"`), `source` and `ptag`; and `triggering_event` (the event-header extension's JSON, decoded). In templates, use `{% if request.htmx %}`. Reading either marks the response `Vary: HX-Request`, so caches and conditional GETs keep partials and whole pages apart.
- **Responses:**
  - `hx_redirect(url)` makes the browser load a page. A plain redirect would be followed by htmx and the result swapped in.
  - `hx_refresh()` reloads the page.
  - `hx_location(path; target = "#main", ...)` loads `path` with htmx and pushes it to the history.
  - `hx_push_url`, `hx_replace_url`, `hx_retarget`, `hx_reswap` and `hx_reselect` set those headers on a response.
  - `hx_trigger(resp, events; after = :receive | :settle | :swap)` triggers client-side events. `events` is a name, a vector of names, or a Dict of name => detail.
  - `hx_stop_polling()` answers 286.
  - `hx_ptag((req; kw...) -> tag)(view)` (django-htmx's `ptag`, for htmx 4's hx-ptag extension): a poll that sends the content's current tag gets 304 without running the view, and other responses carry the tag.
- **Forms:** `form_status(form)` is 422 for a submitted form with errors, and 200 otherwise. Re-render the form's partial with that status: `{% htmx_script %}` tells htmx to swap 422 responses, so the errors appear in place, while tests and logs still see the failure.
- **Messages:** after an htmx request, messages still queued are appended to the HTML response as `<div id="messages" hx-swap-oob="true">`. Give your base template a `<div id="messages">` for them to replace. The markup is `juango/htmx_messages.html` (override it in your templates), and `HTMX_OOB_MESSAGES = false` turns it off. This, and the `Vary` header, are done by `HtmxMiddleware`, which is in the default `MIDDLEWARE`.
- **Tests:** `get(client, "/posts/"; htmx = true)` sends `HX-Request`. `htmx = (target = "results", boosted = true)` adds other headers. `assert_htmx(resp; redirect = "/done/", trigger = "post-saved")` checks the response headers.

#### Live views (experimental)

Live views are server-rendered pages that stay connected, in the manner of Phoenix LiveView. The page is
rendered as ordinary HTML, so it works without JavaScript and can be indexed. Then a small script
(`juango/live.js`) opens a WebSocket to the same URL. The server keeps a view for the page in a
task: each browser event updates its state, and the server renders the `{% liveview %}` part again
and sends what changed (a patch against the HTML the browser has, or the whole part when that's
smaller), which the browser morphs into the page (with the vendored Idiomorph, so focus and typing survive).

```julia
Base.@kwdef mutable struct Chat <: LiveView         # fields are the template's variables
    room::String = ""
    lines::Vector{String} = String[]
end
function Juango.mount(v::Chat, req, params)       # for the page, and when the socket (re)connects
    v.room = params["room"]                       # URL parameters and the query string
    subscribe("chat:" * v.room)
end
function Juango.handle_event(v::Chat, name, params)
    name == "say" && publish("chat:" * v.room, params["text"])   # to every open page in the room
    name == "leave" && return live_redirect("/")
end
Juango.handle_info(v::Chat, line) = push!(v.lines, line)

urlpatterns = [live("chat/<str:room>/", Chat, "chat.html"; name = "chat")]
```

```
{% extends "base.html" %}
{% block content %}{% liveview %}
  <ul>{% for line in lines %}<li>{{ line }}</li>{% endfor %}</ul>
  <form j-submit="say"><input name="text" autocomplete="off"><button>Send</button></form>
{% endliveview %}{% endblock %}
```

- **Bindings:**
  - `j-click="name"` sends the element's `j-value-*` attributes as parameters.
  - `j-submit="name"` on a form sends its fields. Its files are uploaded over the socket first, in chunks, and arrive as `UploadedFile`s (in memory, or temporary files past `FILE_UPLOAD_MAX_MEMORY_SIZE`).
  - `j-change="name"` fires on input in a field, or in any field of a form that has the attribute. It sends the form's fields and `_target`, debounced by `j-debounce` milliseconds (150 by default).
  - `j-keydown="name"` sends `key` and `value`; add `j-key="Enter"` to fire only for that key.
- **Pub-sub:** `subscribe(topic)` in `mount` delivers `publish(topic, msg)` to `handle_info` while the page is open. Within one process by default; with `LIVE_PUBSUB = :postgres`, to every process using the same PostgreSQL database, through `LISTEN`/`NOTIFY` (sent when the current transaction commits). The message must then be something the cache's JSON serializer stores (it arrives decoded, with its types), at most about 7 KB. Outside live views, `ch = subscribe_channel("notifications:$(user.id)")` gives a `Channel` of the published messages, for a server-sent-events stream, a `websocket` handler or a background task (Django Channels' group layer); `unsubscribe(ch)` closes it.
- **Forms:** `LiveForm(d -> ContactForm(d))` validates as the user types (`<form j-change="validate" j-submit="save">`, with `live_change!(v.form, params)` and `live_submit!(v.form, params)` in `handle_event`), showing errors only for the fields they've changed, and every field's once they submit. The template renders `form.form` as any form.
- **Keeping state across a reconnect:** with `Juango.live_snapshot(::Type{Chat}) = true`, the browser holds a signed copy of the view's fields (refreshed with each render) and sends it back when it reconnects, so the view gets its state back instead of starting afresh. The fields must be values the cache's JSON serializer stores; snapshots expire after `LIVE_SNAPSHOT_MAX_AGE` seconds.
- **Connections:** the WebSocket has the session and `req.user`, as usual, and the browser's `Origin` must be this site. Throwing `Http404` or `PermissionDenied` in `mount` refuses the socket. A dropped connection reconnects with backoff and mounts a fresh view (form fields keep what was typed), unless the view keeps snapshots. A failing handler closes the socket, so the page reconnects and remounts.
- **Tests:** `lt = live_test(Chat, "chat.html"; params = Dict("room" => "a"), user = u)`. Then `live_event!(lt, "say", Dict("text" => "hi"))`, `live_info!(lt, msg)` and `live_flush!(lt)` (for published messages) each return the live part's HTML. `lt.view` is the view and `lt.redirect` the last redirect. Juango's own tests drive `live.js` in headless Chromium (`test/browser.jl`, with `JUANGO_BROWSER_TESTS=1`).
- **Costs and limits:**
  - Each open page holds a task, a view and its request. Every change re-renders the live part on the server; only the changed span is sent.
  - A view whose state grows past `LIVE_MAX_STATE_BYTES` (1 MB) is closed, a session can have `LIVE_MAX_VIEWS_PER_SESSION` (20) open and the process `LIVE_MAX_VIEWS` (10,000), and messages and uploads are capped by `LIVE_MAX_MESSAGE_BYTES` and `LIVE_MAX_UPLOAD_BYTES`.
  - With several server processes, a load balancer must keep each socket on one process (any process can mount a view: its state is rebuilt, or restored from the snapshot, on reconnect).

### Forms

```julia
@form ContactForm begin
    name    = CharField(max_length=100)
    email   = EmailField()
    message = TextField(validators=[s -> length(s) > 10 || "Too short."])
end

function contact(req)
    form = ContactForm(req.method == "POST" ? req.POST : nothing)
    if req.method == "POST" && is_valid(form)
        send_mail(form.cleaned_data[:email], ...)
        message!(req, :success, "Thanks!")
        return redirect("contact")
    end
    render(req, "contact.html", Dict("form" => form))   # {{ form }} / {{ form.as_div }} / {{ form.email }}
end

form = ModelForm(Post; data=req.POST, instance=post, fields=[:title, :body])
is_valid(form) && save!(form)
```

For cross-field validation, define `Juango.clean_form(f::Form, ::Val{:ContactForm})` and call `add_error!`.

**More form fields and rendering:**

```julia
@form OrderForm begin
    customer = ModelChoiceField(filter(Customer; active = true))          # cleaned value: the object
    sku      = ModelChoiceField(Product; to_field_name = :sku)            # submits a field other than the key
    extras   = ModelMultipleChoiceField(Extra; label_from_instance = e -> uppercase(e.name))
    qty      = TypedChoiceField(["1" => "One", "2" => "Two"]; coerce = x -> parse(Int, x))
    days     = MultipleChoiceField(["mon" => "Monday", "tue" => "Tuesday"])
    code     = RegexField(r"^[A-Z]{3}\d{2}$"; error_message = "Like ABC12.", template_name = "fields/code.html")
    contact  = ComboField([CharField(max_length = 40), EmailField()])
end

ModelForm(Post; field_classes = Dict(:slug => SlugField(max_length = 30)),          # a different form field
          formfield_callback = f -> f.name === :internal ? nothing : f)              # change or leave out each field
```

```
{{ form.code.as_field_group }}      {# label, help text, errors and widget (Django 5) #}
{{ form.as_div }}  {{ form.as_table }}  {{ form.as_p }}
```

- **Model choices.** `ModelChoiceField` and `ModelMultipleChoiceField` work in any form. Their querysets are read when the form is rendered and validated, so they're always current. `ModelChoiceIterator(field)` gives the `(value, label)` choices, as Django's `field.choices`; each value is a `ModelChoiceIteratorValue` that reads as the key and keeps the object as `.instance`, so a widget's `create_option` can add attributes from it. `iterator = MyIterator` (a subtype of `AbstractModelChoiceIterator` with a `field`, and its own `Juango.iterator_choice(it, obj)`) changes them.
- **Field groups.** `as_field_group` uses the field's `template_name`, else the renderer's `field_template_name` (`django/forms/field.html`: label, help text, errors, widget, as each row of `as_div`). `render(form[:name]; template_name)` renders one field with another template.
- **Other field types.** Decimal, time, duration, IP address and file path fields work in forms too.

#### Media, widgets, multi-value fields and renderers

```julia
@form EventForm begin
    title = CharField(widget = Widget(:text; attrs = Dict("class" => "wide"), media = Media(js = ["js/title.js"])))
    starts = SplitDateTimeField()                   # a date and a time input, one DateTime
    code = MultiValueField([CharField(max_length = 3), IntegerField()];
                           compress = vs -> "$(vs[1])-$(vs[2])", decompress = v -> split(v, '-'))
end
form = EventForm(; media = Media(css = Dict("all" => ["css/forms.css"])))
```

- `{{ form.media }}` renders the `<link>` and `<script>` tags of the form's `Media` and its widgets'. Relative paths go through `{% static %}`.
- `+` combines media as Django's `Media.merge`: the files of each media keep their order (a topological sort, so `Media(js = ["a", "c"]) + Media(js = ["a", "b", "c"])` renders a, b, c), each file once, the CSS by medium in alphabetical order. Media listing the same files in opposite orders log a warning when rendered ("Detected duplicate Media files in an opposite order: ...", Django's MediaOrderConflictWarning) and keep the order first seen. `m.js` and `m.css` (or `Juango.media_js(m)` and `Juango.media_css(m)`, which warn) are the merged entries, `m.js_lists` and `m.css_lists` the media's lists, and `Juango.media_merge(lists...)` merges any lists.
- A Media entry can carry attributes of its own, as Django's `Script` and `Stylesheet` (Juango's `Script` and `MediaStylesheet`; `Stylesheet` is the feeds' one): `Media(js = [Juango.Script("js/app.js"; type = "module"), "js/plain.js"], css = Dict("all" => [Juango.Stylesheet("css/print.css"; media = "print")]))` (`async = true` renders bare). A `mark_safe` tag is an entry too, written as it is. `Juango.render_media(media; attrs = Dict("nonce" => n))` adds attributes to every tag (an attribute an entry already has is an error, as Django's), and `{% csp_nonce_attr form.media %}` renders the tags with the request's CSP nonce.
- A `MultiValueField` reads inputs `name_0`, `name_1`, ..., cleans each with its field, and `compress`es them. An `ArgumentError` thrown by `compress` becomes the field's error.
- Django's widget classes render on their own: `render(TextInput(attrs = Dict("class" => "fun")), "email", value)`, and `TextInput`, `NumberInput`, `EmailInput`, `URLInput`, `ColorInput`, `SearchInput`, `TelInput`, `PasswordInput(render_value = true)`, `HiddenInput`, `MultipleHiddenInput`, `FileInput`, `ClearableFileInput`, `DateInput(format = "%d/%m/%Y")`, `DateTimeInput`, `TimeInput`, `CheckboxInput(check_test = ...)`, `Textarea`, `Select(choices = [...])`, `SelectMultiple`, `NullBooleanSelect`, `RadioSelect`, `CheckboxSelectMultiple`, `MultiWidget([...]; decompress)`, `SplitDateTimeWidget` and `SelectDateWidget`. A field takes any of them (`CharField(widget = EmailInput())`); its choices, id, `required` and `maxlength` go to the widget. `value_from_datadict`, `value_omitted_from_data`, `format_value`, `get_context`, `optgroups`, `id_for_label` and `use_required_attribute` work as Django's. A custom widget subtypes `AbstractWidget`, keeps a built-in widget in its field `base`, and overrides the hooks it needs (`Juango.format_value(w::MyWidget, v) = ...`). A widget whose `template_name` isn't one of Django's renders with that template (its context has `widget`).
- **Templates and renderers** (Django's). Forms, formsets, fields, labels, error lists and widgets render with Django's templates (`django/forms/div.html`, `field.html`, `label.html`, `errors/list/ul.html`, `formsets/div.html`, `widgets/text.html` ...), which Juango ships; Juango renders its own copies in Julia (the same HTML, faster) unless another template takes their place:
  - `render(form; template_name, context, renderer)` (`{{ form }}`), `render(formset; ...)` and `render(form[:name]; ...)`; `get_context(form)` is what a form template gets (`form`, `fields` as `(field, errors)` pairs, `hidden_fields`, `errors`).
  - `Form(...; template_name, template_name_div, template_name_p, template_name_table, template_name_ul, template_name_label, renderer)` (also `ModelForm` and `@form` forms), and `formset_factory(...; template_name, template_name_div, ..., renderer)` (and the model and inline factories): the templates `{{ form }}`, `as_div` ... and `label_tag` use.
  - `FORM_RENDERER` (or a form's `renderer`): `Juango.DjangoTemplates()`, the default, where Django's built-in templates always win, or `Juango.TemplatesSetting()`, where your project's `django/forms/...` templates (in `TEMPLATE_DIRS` or an app's `templates/`) replace Juango's for every form, widget included, as Django's. Both take `form_template_name`, `formset_template_name` and `field_template_name`; Django's dotted names work too (`FORM_RENDERER = "django.forms.renderers.TemplatesSetting"`). `form_renderer(form)` is the one a form uses.
  - `FORM_RENDERER = TemplateFormRenderer()` renders `{{ form }}` with `juango/forms/div.html` (or your `form_template`), whose context is Juango's own (`fields` are the visible fields). `render_form(form; template)` renders one form with such a template.

#### Styling fields in the template

Classes, placeholders and other attributes belong in the template, not the form class (django-widget-tweaks' idea, built in):

```
{% render_field form.title class="input" placeholder="Title" %}
{% render_field form.body class+="wide" rows="4" %}        {# += adds to the widget's own class #}
{{ form.email|add_class:"input"|attr:"autocomplete:email" }}
{{ form.email|add_error_class:"is-invalid" }}              {# only when the field has errors #}
```

They work on every widget: inputs, selects, textareas, checkboxes, radio lists and template widgets. The filters are `add_class`, `attr` (`"name:value"`, or `"name"` for an attribute without a value), `set_attr`, `append_attr`, `set_data` (`data-` attributes), `add_error_class`, `add_error_attr`, `add_required_class`, `field_type` and `widget_type`. A field's `name`, `id` and `type` stay its own.

#### Form templates and layouts

`{% form form %}` renders a whole form, and `{% field form.email placeholder="you@example.com" %}` one field (label, widget, help text, errors), through a template pack: `"plain"` (the default), `"bootstrap5"` or `"tailwind"`, set with `FORM_TEMPLATE_PACK` or per tag (`{% form form pack="bootstrap5" %}`). A pack is `juango/forms/packs/<name>/field.html` and `form.html`; override either, or add a pack of your own, in your templates directory. Classes from the template combine with the pack's. `form_html(form)` and `field_html(bf)` do the same from Julia.

For more than a column of fields, a layout (django-crispy-forms' idea):

```julia
using Juango.Layout
contact = FormLayout(Fieldset("Contact", :name, FormField(:email; placeholder = "you@example.com")),
                     Row(Column(:city), Column(:postcode; class = "col-3")), RawHTML("<hr>"), Submit("Send"))
```

`{% form form layout=contact %}` renders the fields the layout places (hidden fields always) in fieldsets, rows and columns, with the pack's classes. The pieces are `FormLayout`, `Fieldset`, `Row`, `Column`, `Div`, `RawHTML`, `Submit` and `FormField(:name; attributes...)` (`add_class = "x"` adds to the pack's class).

#### Dates and numbers as people type them

Date, datetime and time fields accept the active language's formats, as Django's locale formats:
`11/15/2026` and `Nov 15, 2026` in English, `15.11.2026` in German, `15/11/2026` in French. ISO 8601
is always accepted, and two-digit years fall in 1969-2068. `input_formats = ["%d|%m|%Y"]`
(strftime directives) adds formats to one field. `DATE_INPUT_FORMATS`, `DATETIME_INPUT_FORMATS` and
`TIME_INPUT_FORMATS` serve languages Juango has no formats for. Simplified and Traditional Chinese
also accept `2016年9月5日` (Django's `%Y年%n月%j日` format, with `%n` and `%j` read as the month and day
without leading zeros). Django skips that format because Python's strptime has no `%n`, so Django
rejects these dates. Number fields with
`localize = true` accept `1.234,5` in German.

Widgets and fields:
- `DateField(widget = SelectDateWidget(years = 2020:2030))` shows three selects, in the order the language writes dates.
- `SplitDateTimeField(widget = SplitHiddenDateTimeWidget())` puts the date and time in hidden inputs.
- `NullBooleanField()` gives yes, no or unknown (`true`, `false`, `nothing`).

Forms also have:
- `errors_json_data(form)` and `errors_as_json(form)`, for API and htmx responses, each message with its code;
- `has_error(form, :email, "invalid")` and `error_codes(form, :email)`: errors keep Django's codes (`"required"`, `"invalid"`, `"max_length"`, a validator's, or a clean's `ValidationError(msg; code = "password_mismatch")`), so a view can tell one error from another whatever the language;
- `errors_as_data(form)[:email][1].code`: the errors as ValidationErrors of one message each (Django's `form.errors.as_data()`); `ErrorDict(form)` and an `ErrorList` take `errors_as_data`, `errors_json_data` and `errors_as_json` (`escape_html = true` escapes the messages) too, and `{{ form.errors.as_json }}`, `.get_json_data` and `.as_data` in templates; `push!(list, msg_or_error)` adds to an `ErrorList`;
- `Form(...; field_order = [...])` and `order_fields!`;
- `use_required_attribute = false`. Formset forms never have the `required` attribute, as in Django.

`legend_tag(bf)` labels a radio or checkbox group.

#### Validators and error messages

Model and form fields take `validators = [...]`: Django's set (`RegexValidator`, `EmailValidator`,
`URLValidator`, `MinValueValidator`, `MaxValueValidator`, `MinLengthValidator`,
`MaxLengthValidator`, `StepValueValidator`, `DecimalValidator`, `ProhibitNullCharactersValidator`,
`DomainNameValidator(; accept_idna = true)`/`validate_domain_name`, `validate_slug`, `validate_ipv46_address`,
`int_list_validator`, ...) or any function returning
`nothing` when the value is fine and a message otherwise (or throwing `ValidationError(msg; code)`).
Form fields also take `min_value`, `max_value`, `step_size` and `min_length`, which add those
validators. They check what Django's check: `EmailValidator` takes quoted local parts and bracketed
IP addresses and refuses more than 320 characters; `URLValidator` refuses IPv4 addresses with leading
zeros and hyphens at the ends of labels; neither lets a trailing newline through. Validators with the
same settings are `==`, as Django's.

Every message has a code, and `error_messages` replaces it per field. On a model field it carries
into its ModelForms; `ModelForm(...; error_messages = Dict(:field => Dict(...)))` overrides it:

```julia
qty = IntegerField(min_value = 1, error_messages = Dict("min_value" => "At least %(limit_value)s.", "invalid" => "Digits only."))
code = CharField(max_length = 8, validators = [RegexValidator(r"^[A-Z]+$"; code = "caps")],
                 error_messages = Dict("required" => "A code, please.", "caps" => "Capitals only."))
```

The codes: `required`, `invalid`, `max_length`, `min_length`, `min_value`, `max_value`,
`step_size`, `invalid_choice`, `unique`, `max_digits`, `max_decimal_places`, `max_whole_digits`,
and for files `empty`, `invalid_image` and `contradiction`.

A `ValidationError` keeps each message's template, code and params, as Django's: `Juango.clean(field, value)`
throws one whose `e.code` is the field's code (`"required"`, `"max_length"`...) when it has one message,
`e.message` and `e.params` are that message's, `e.error_list` has every message as an error of its own (with its
code), `e.error_dict` the same by field (`nothing` for an error that is only a list), and `e.message_dict` the texts
by field.

### Formsets

```julia
LineFormSet = formset_factory(LineForm; extra = 2, can_delete = true, can_order = true,
                              min_num = 1, validate_min = true, clean = fs -> ...)
fs = LineFormSet(req.method == "POST" ? req.POST : nothing; initial = [Dict(:name => "a")])
is_valid(fs) && cleaned_data(fs)            # one Dict per filled-in, non-deleted form

PostFormSet = modelformset_factory(Post; fields = [:title, :published], extra = 1, can_delete = true)
fs = PostFormSet(req.POST; queryset = filter(Post; author = req.user))
is_valid(fs) && save!(fs)                   # fs.new_objects, fs.changed_objects, fs.deleted_objects

CommentFormSet = inlineformset_factory(Post, Comment; fields = [:name, :body], extra = 3)
fs = CommentFormSet(req.POST; instance = post)   # the foreign key to the post is set on save
```

The factories also take `deletion_widget` and `ordering_widget` (a widget, a widget type such as `HiddenInput`, or
`fs -> widget`: Django's `deletion_widget` and `get_deletion_widget()`) for the DELETE and ORDER fields, and
`get_form_kwargs = (fs, index) -> Dict(...)`, each form's own keyword arguments in place of `form_kwargs` (`index`
from 0, `nothing` for the empty form).

```
<form method="post">{% csrf_token %}
  {{ formset.management_form }}
  {% for form in formset %}{{ form }}{% endfor %}
</form>
```

- **What's skipped.** Blank extra forms are ignored. Forms marked `DELETE` are skipped, and unchanged objects aren't re-saved.
- **Model formsets** carry a hidden `id` per form. Ids are matched against the queryset, so a tampered id can't reach other rows.
- **`formset.empty_form`** renders a form with `__prefix__` in place of the index, for adding rows with JavaScript.
- **`add_error!(formset, msg)`** adds a formset-wide error from a `clean` function.

#### Nested forms

A form with child formsets, to any depth, so a record and its children (or a JSON document of lists in lists) edit as one form. Prefixes are built from the path (`plates-0-blocks-2-label`); every level can delete and order its rows; `has_changed(tree)` says whether anything below changed; and `cleaned_data(tree)` gives back a document of the same shape, in its order, keeping keys no form edits. Rails' nested attributes are the model; Django leaves you to nest formsets by hand.

```julia
spec = (; plates = nested_formset(PlateForm; extra = 1, can_delete = true, can_order = true,
                                  children = (; blocks = nested_formset(BlockForm; extra = 1, can_delete = true))))
tree = nested_form(SheetForm; data = req.method == "POST" ? req.POST : nothing, initial = format.specification, children = spec)
if is_valid(tree)                          # every level, every error
    format.specification = cleaned_data(tree)
    save!(format)
end
```

```
{{ tree.form }}{{ tree.plates.management_form }}
{% for plate in tree.plates %}
  {{ plate.form }}{{ plate.blocks.management_form }}
  {% for block in plate.blocks %}{{ block.form }}{% endfor %}
{% endfor %}
```

`{{ tree }}` renders all of it, and `empty_form(tree.plates)` gives a row with `__prefix__` for adding rows in the page, and `nested_row(spec.plates, "plates", n)` renders row `n` for an htmx view that adds one (the page then raises `plates-TOTAL_FORMS`). A row's form is made with `F(data; prefix, initial)`, so it can be worked out from the row's initial values. Over models, `nested_model_form(Order; fields = [...], nested = [:items => (fields = [:product, :qty], extra = 1, can_delete = true)])` edits an object and its children (an inline formset per relation; a child's options take a `nested` of their own for its children, to any depth), and `save!(tree)` saves everything in one transaction. In the admin, a `StackedInline` takes `inlines = [TabularInline(Slot)]`: each row shows its own children's inline, validated and saved with the rest (as django-nested-admin).

### File uploads

```julia
configure!(MEDIA_ROOT = joinpath(BASE_DIR, "media"), MEDIA_URL = "/media/")   # startproject sets MEDIA_ROOT

@model struct Document
    title  = CharField(max_length = 100)
    file   = FileField(upload_to = "docs/%Y/%m/", validators = [FileExtensionValidator(["pdf"]), MaxFileSizeValidator(5_000_000)])
    cover  = ImageField(upload_to = "covers/", blank = true, width_field = :cover_w, height_field = :cover_h)
    cover_w = IntegerField(null = true, editable = false)
    cover_h = IntegerField(null = true, editable = false)
end

form = ModelForm(Document; data = req.POST, files = req.FILES)    # <form enctype="multipart/form-data">
is_valid(form) && save!(form)
doc.file.url, doc.file.size, doc.file.path, read(doc.file), doc.cover.width
create(Document; title = "x", file = req.FILES["file"])           # an UploadedFile is stored by save!
```

- **No file.** A file field without a file holds an empty `FieldFile` (name `""`), as Django's does, on a new object as on a loaded one, so `isempty(doc.cover)` (or `{% if doc.cover %}`) works everywhere. During a ModelForm's validation the field holds the `UploadedFile` itself, which `isempty` also accepts. Assigning `nothing` clears it.
- **Uploads.** `req.FILES` holds the uploads (`getlist` for `multiple` inputs). Each is an `UploadedFile` with a name, content type, size and bytes.
- **Storage.** Files go through a storage, `FileSystemStorage` by default. The `STORAGES` setting names storages, as in Django:
  ```julia
  configure!(STORAGES = Dict(
      "default"     => Dict(:BACKEND => FileSystemStorage, :OPTIONS => Dict(:location => "/srv/media")),
      "staticfiles" => Dict(:BACKEND => :manifest),          # or :static
      "scratch"     => Dict(:BACKEND => InMemoryStorage)))   # keeps files in memory, handy in tests
  storages("scratch")                                    # the instance
  FileField(storage = "scratch")                         # a field can name one
  ```
  A backend is a `Storage` value, a type or function called with the `OPTIONS`, or `:filesystem`/`:memory`. A storage implements `save_file`, `read`, `exists`, `size`, `delete_file` and `url`, and optionally `path` and `listdir`, so other backends (a cloud bucket, say) plug in the same way. `DEFAULT_FILE_STORAGE` still works when `STORAGES` has no `"default"`.
- **S3 and compatible buckets (django-storages).** `:BACKEND => S3Storage` keeps files in an S3 bucket: AWS, or anything with its API (MinIO, Cloudflare R2, Backblaze B2, Wasabi). Juango signs the requests itself (AWS Signature Version 4), so no AWS SDK is needed:
  ```julia
  configure!(STORAGES = Dict("default" => Dict(:BACKEND => S3Storage)),
             AWS_STORAGE_BUCKET_NAME = "my-media", AWS_S3_REGION_NAME = "eu-west-2",
             AWS_ACCESS_KEY_ID = ENV["AWS_ACCESS_KEY_ID"], AWS_SECRET_ACCESS_KEY = ENV["AWS_SECRET_ACCESS_KEY"])
  # elsewhere: AWS_S3_ENDPOINT_URL = "https://<account>.r2.cloudflarestorage.com"
  ```
  The settings are django-storages': `AWS_LOCATION` (a prefix for every name), `AWS_DEFAULT_ACL`, `AWS_S3_OBJECT_PARAMETERS` (headers for each upload, such as `"Cache-Control"`), `AWS_S3_FILE_OVERWRITE` (true, so a name already taken is overwritten), `AWS_S3_ADDRESSING_STYLE`, `AWS_S3_CUSTOM_DOMAIN` and `AWS_SESSION_TOKEN`; the same names work as `OPTIONS` (`bucket_name`, `location`, ...). `url` gives a pre-signed URL valid for `AWS_QUERYSTRING_EXPIRE` seconds (3600), or a plain one with `AWS_QUERYSTRING_AUTH = false` or a custom domain. `presigned_url(storage, "PUT", key)` lets a browser upload straight to the bucket. `listdir` and `get_modified_time` work too.
  - **Credentials** are looked up as boto3 does when none are given: the `AWS_ACCESS_KEY_ID`/`AWS_SECRET_ACCESS_KEY`/`AWS_SESSION_TOKEN` environment variables, then a profile (`AWS_S3_SESSION_PROFILE`, `AWS_PROFILE` or `default`) in `~/.aws/credentials` or `~/.aws/config`, then a role: a web identity token (`AWS_WEB_IDENTITY_TOKEN_FILE` and `AWS_ROLE_ARN`, as on EKS), the ECS container endpoint, or the EC2 instance metadata service (IMDSv2). A profile can also have a `credential_process` (a command that prints the credentials as JSON) or an IAM Identity Center (SSO) role (`sso_account_id`, `sso_role_name` and an `sso_session`, or the legacy `sso_start_url`/`sso_region`): the token `aws sso login` cached is exchanged for the role's credentials. As botocore, an `sso_session` profile's token is refreshed through SSO OIDC (its refresh token) within 15 minutes of expiring and written back to the cache, while its client registration lasts; a legacy profile's has to be renewed with `aws sso login`. Temporary credentials are fetched when first used and again before they expire.
  - **Big files** go up in parts (S3's multipart upload) above `AWS_S3_MULTIPART_THRESHOLD` (8 MiB), `AWS_S3_MULTIPART_CHUNKSIZE` at a time, up to `max_concurrency` (10) parts at once. A file or stream is read one part at a time, so at most that many parts are in memory, and S3's 5 GB limit on a single upload doesn't apply. `AWS_S3_TRANSFER_CONFIG = Dict("multipart_threshold" => ..., "multipart_chunksize" => ..., "max_concurrency" => 4, "use_threads" => false)` sets them as boto3's `TransferConfig` (`use_threads = false`: one part at a time).
  - **CloudFront:** with `AWS_S3_CUSTOM_DOMAIN` set to the distribution, `AWS_CLOUDFRONT_KEY` (the PEM RSA private key) and `AWS_CLOUDFRONT_KEY_ID` (its key pair or public key ID), `url` gives CloudFront signed URLs (a canned policy, valid for `AWS_QUERYSTRING_EXPIRE`). `url(storage, name; starts, ip_address, resource)` signs a custom policy instead (not before `starts`, only from an IP range, or for a wildcard `resource` such as `"https://d111.cloudfront.net/videos/*"`), as botocore's `CloudFrontSigner`; `cloudfront_signed_url(url, key, key_id; policy)` signs any policy. An encrypted key works with `AWS_CLOUDFRONT_KEY_PASSWORD` (PKCS#8's PBES2 with AES-CBC, DES-EDE3-CBC or DES-CBC, PBES1 with DES, PKCS#12's Triple DES as `openssl pkcs8 -v1 PBE-SHA1-3DES` writes it, or the traditional `Proc-Type: 4,ENCRYPTED` with AES, DES-EDE3 or DES). Keys are read, and URLs signed, by OpenSSL (OpenSSL_jll): `rsa_private_key` gives a `CryptoKey`, an OpenSSL key rather than numbers. The same goes for the other PEM keys Juango reads, such as Sign in with Apple's (ES256) and Google Cloud Storage's service-account key.
  - **Other options:** `AWS_IS_GZIPPED` gzips the uploads whose type is in `GZIP_CONTENT_TYPES` (CSS, JavaScript, SVG), with `Content-Encoding: gzip`; `read` unzips them. `AWS_S3_USE_SSL = false` talks plain HTTP to AWS, `AWS_S3_VERIFY = false` skips the TLS certificate check, `AWS_S3_PROXIES = Dict("https" => "http://proxy:3128")` goes through a proxy, and `AWS_S3_SIGNATURE_VERSION = "s3"` signs with the legacy Signature Version 2 (HMAC-SHA1) that some older S3-compatible services still want, pre-signed URLs included (`"s3v4"` is the default).
- **Azure, Google Cloud Storage, Dropbox, FTP and SFTP (django-storages).** `:BACKEND => :azure` (`AzureStorage`), `:gcloud` (`GoogleCloudStorage`), `:dropbox` (`DropboxStorage`), `:ftp` (`FTPStorage`) and `:sftp` (`SFTPStorage`) take django-storages' settings and options, and talk to the services' own APIs over HTTP (or FTP's protocol), with no SDK:
  - **Azure Blob Storage:** `AZURE_ACCOUNT_NAME`, `AZURE_ACCOUNT_KEY` (requests are signed with Shared Key) or `AZURE_SAS_TOKEN` or `AZURE_TOKEN_CREDENTIAL` (a function returning an OAuth token), or `AZURE_CONNECTION_STRING` (Azurite's too); `AZURE_CONTAINER`, `AZURE_LOCATION`, `AZURE_OVERWRITE_FILES` (false), `AZURE_URL_EXPIRATION_SECS` (`url` gives SAS URLs valid that long, with `parameters` such as `content_disposition`), `AZURE_CUSTOM_DOMAIN`, `AZURE_CACHE_CONTROL`, `AZURE_OBJECT_PARAMETERS`, `AZURE_SSL`, `AZURE_ENDPOINT_SUFFIX`, `AZURE_UPLOAD_MAX_CONN` (blocks uploaded at once: blobs over 64 MiB go up in blocks). With `AZURE_TOKEN_CREDENTIAL`, `url` gives user delegation SAS URLs, as django-storages: the storage gets a user delegation key (Get User Delegation Key, valid for 7 days) with the token and keeps it until a URL would outlive it; `azure_blob_sas(...; user_delegation_key)` signs one by hand (the string to sign follows the `api_version`).
  - **Google Cloud Storage:** `GS_BUCKET_NAME`, `GS_CREDENTIALS` (a service account's JSON key file or its Dict; else Application Default Credentials: `GOOGLE_APPLICATION_CREDENTIALS`, gcloud's user credentials, or the metadata server on Google Cloud), `GS_LOCATION`, `GS_DEFAULT_ACL`, `GS_QUERYSTRING_AUTH` (V4 signed URLs valid for `GS_EXPIRATION`, signed with the key, or through IAM `signBlob` with `GS_IAM_SIGN_BLOB`/`GS_SA_EMAIL`), `GS_CUSTOM_ENDPOINT`, `GS_FILE_OVERWRITE`, `GS_IS_GZIPPED`, `GS_OBJECT_PARAMETERS`, `GS_BLOB_CHUNK_SIZE` (resumable uploads in chunks; bigger than 8 MiB ones always are). `STORAGE_EMULATOR_HOST` points it at an emulator.
  - **Dropbox:** `DROPBOX_OAUTH2_TOKEN`, or `DROPBOX_APP_KEY`, `DROPBOX_APP_SECRET` and `DROPBOX_OAUTH2_REFRESH_TOKEN` (short-lived tokens refreshed as needed); `DROPBOX_ROOT_PATH`, `DROPBOX_WRITE_MODE` (`"add"` or `"overwrite"`), `DROPBOX_TIMEOUT`. Files over 4 MiB go up in an upload session; `url` is a temporary link.
  - **FTP:** `FTP_STORAGE_LOCATION = "ftp://user:password@host:21/path"` (`aftp://` for active mode), `FTP_STORAGE_ENCODING` (latin-1 or utf-8), `FTP_ALLOW_OVERWRITE`, and `base_url` (MEDIA_URL) for the URLs; missing directories are made. `ftps://` is explicit FTP over TLS, as ftplib's `FTP_TLS`: `AUTH TLS` before the login, then `PBSZ 0` and `PROT P`, so the file transfers are encrypted too (each data connection resumes the control connection's TLS session, as vsftpd and ProFTPD require). Unlike ftplib, the server's certificate is checked against the system's roots; give `tls_ca_file` for a private CA, or `tls_verify = false` to skip the check as ftplib does.
  - **SFTP:** `:BACKEND => :sftp` (`SFTPStorage`) takes django-storages' settings: `SFTP_STORAGE_HOST`, `SFTP_STORAGE_ROOT`, `SFTP_STORAGE_PARAMS` (paramiko's `connect` keywords: `port`, `username`, `password`, `pkey` (a key's text), `key_filename` (one or a list), `passphrase`, `timeout`, `allow_agent`, `look_for_keys`, `compress`), `SFTP_STORAGE_INTERACTIVE` (ask for a password on the terminal), `SFTP_STORAGE_FILE_MODE`, `SFTP_STORAGE_DIR_MODE`, `SFTP_STORAGE_UID`, `SFTP_STORAGE_GID`, `SFTP_KNOWN_HOST_FILE` (`~/.ssh/known_hosts` by default) and `SFTP_BASE_URL` (MEDIA_URL). SSH is libssh2's (LibSSH2_jll, a Julia standard library), run non-blocking over Juango's own sockets. Logging in tries, as paramiko, the key given, the key files, ssh-agent, `~/.ssh/id_ed25519`, `id_ecdsa` and `id_rsa`, then the password (keyboard-interactive if that's all the server offers). The host key is checked against known_hosts (hashed entries too): a listed host must show a listed key (only those key types are asked for), else `SSHHostKeyError`; an unlisted host is accepted, as django-storages' `AutoAddPolicy`, unless `missing_host_key_policy = :reject`. One connection is kept per storage (opened again if it broke; `close(storage)` closes it), missing directories are made, and "no such file" is a `SystemError` (ENOENT). As with the other remote storages, `open` reads only.
- **Working with a stored file (Django's FieldFile).** `save!(doc.file, "report.pdf", content)` stores `content` (bytes, a string, an `UploadedFile`, `ContentFile(bytes, name)` or an IO) under a name made by the field's `upload_to` and saves the object (`save = false` doesn't); `delete!(doc.file)` removes the file and clears the field (an `ImageField`'s width and height fields too). `open(doc.file) do io ... end` reads it (`open(doc.file, "w")` rewrites it on disk), `chunks(doc.file; chunk_size = 65536)` gives its bytes a piece at a time, and `doc.file.instance`, `.field` and `.storage` are what it belongs to.
- **FileSystemStorage's options.** `FileSystemStorage(location = "/srv/media", base_url = "/media/", file_permissions_mode = 0o640, directory_permissions_mode = 0o750, allow_overwrite = true)`, as Django's (also as `OPTIONS` in `STORAGES`): the modes default to `FILE_UPLOAD_PERMISSIONS` and `FILE_UPLOAD_DIRECTORY_PERMISSIONS` (each directory made gets it), and `allow_overwrite` replaces a file saved under a taken name instead of finding another. `open(storage, name, mode)` opens a stored file, and `get_accessed_time` joins `get_modified_time` and `get_created_time`.
- **Storage hooks.** A storage of your own can define `get_available_name(s, name; max_length)`, `get_alternative_name(s, file_root, file_ext)` (the `_a8Xk2Lq` suffix), `get_valid_name(s, name)` and `generate_filename(s, filename)`, as Django's overridable methods; a file field's `generate_filename(field, obj, filename)` runs `upload_to` and then the storage's `generate_filename` (`..` refused, the last part made valid, for an `upload_to` function's names too).
- **Safe file names.** Names are sanitised, can't escape `MEDIA_ROOT`, and never overwrite (unless the storage allows it): an existing name gets a random suffix before its extensions (`report_a8Xk2Lq.tar.gz`, Django's `get_available_name`). An upload's stored name is kept within the field's `max_length` by shortening it, so a long file name can't overflow the column. `exists` is true for directories too, `delete_file` removes an empty directory, and `url` quotes names as Django does (no leading slashes, backslashes as slashes). `get_modified_time(storage, name)` and `get_created_time` give a stored file's times (aware with `USE_TZ`).
- **Images.** `ImageField` accepts PNG, GIF, JPEG and WebP. Juango reads the size itself, so no image library is needed.
- **Private uploads.** `path("media/<path:name>", protected_media(allow = (req, name) -> owns(req.user, name)))` serves files only to users `allow` lets through (by default, anyone logged in), confined to MEDIA_ROOT, with `Content-Security-Policy: sandbox` and `nosniff`, and anything but a plain image sent as a download, so an upload can never run as one of the site's pages. `sendfile = :x_accel_redirect` (nginx) or `:x_sendfile` lets the web server send the bytes.
- **Several files in one field.** `MultipleFileField(max_files = 10)` (a form field; `images = true` checks each is an image) renders `<input type="file" multiple>` and cleans to a `Vector{UploadedFile}`, each checked like a `FileField`'s upload. When required, choosing nothing is an error. Save each one yourself, say as a row of a related model.
- **Forms and admin.** Forms show the current file with a "Clear" checkbox when the field is optional, and the admin handles uploads.
- **Testing.** The test client uploads when the data contains an `UploadedFile`: `post(c, url, Dict("file" => UploadedFile("a.txt", "hi")))`.
- **Serving.** With `DEBUG`, the development server serves `MEDIA_URL`. In production, serve `MEDIA_ROOT` from your web server.
- **Deleting objects keeps their files**, as in Django. Use `delete!(obj.file)` or `delete_file` to remove them.


**Big uploads and upload handlers.** The server reads a request body from HTTP.jl's stream 64 KiB at a time, and once it's past `FILE_UPLOAD_MAX_MEMORY_SIZE` (2.5 MB) it goes on into a temporary file in `FILE_UPLOAD_TEMP_DIR` instead of memory (up to `FILE_UPLOAD_MAX_SIZE`, 100 MB, for uploads). A multipart body is parsed when `req.POST` or `req.FILES` is first read, as Django's: a chunk at a time, each file's data handed to the request's upload handlers, `req.upload_handlers`, made for each request from `FILE_UPLOAD_HANDLERS` (default `[MemoryFileUploadHandler, TemporaryFileUploadHandler]`). The first keeps the files of a request of up to `FILE_UPLOAD_MAX_MEMORY_SIZE` bytes (the whole body, as Django's) in memory; the second writes those of a bigger one, as they arrive, to temporary files (`temporary_file_path(f)`, removed when the request is done; `FileSystemStorage` copies them into place rather than reading them). A handler of your own is a `Juango.FileUploadHandler` with methods of Django's API: `new_file(h, field_name, file_name, content_type, content_length, charset, content_type_extra)`, `receive_data_chunk(h, data, start)` (return the data for the next handler, or `nothing`), `file_complete(h, size)` (an `UploadedFile` or `nothing`), and optionally `handle_raw_input`, `upload_complete`, `upload_interrupted` and `chunk_size`; it can throw `StopUpload()`, `SkipFile()` or `StopFutureHandlers()`. A view can change the list before reading `req.POST` (`pushfirst!(req.upload_handlers, QuotaHandler())`; afterwards that's an error), so with CsrfViewMiddleware, which reads `req.POST`, such a view is `csrf_exempt` and checks the token itself, as in Django. (A value with a method of the older `Juango.upload_file(handler, field, filename, content_type, data)` still works as a handler, given each whole file.) `req.body` reads a spooled body when asked for, but refuses a multipart one over `DATA_UPLOAD_MAX_MEMORY_SIZE` (a 400, Django's RequestDataTooBig); `read(req, n)`, `readline(req)`, `eachline(req)` and `eof(req)` read the body as a stream, so with `DATA_UPLOAD_MAX_MEMORY_SIZE = nothing` a view can take a big PUT a piece at a time (with the limit set, a bigger non-multipart body is refused when it arrives, where Django refuses it when it's read). `FILE_UPLOAD_PERMISSIONS` (default `0o644`) and `FILE_UPLOAD_DIRECTORY_PERMISSIONS` set the modes of what `FileSystemStorage` writes.
### Auth, sessions, CSRF, messages

- `User` model with PBKDF2-SHA256 password hashes in Django's format, so existing Django hashes verify.
- `authenticate`, `login!`, `logout!`, `create_user`, `create_superuser`, `login_required`, `staff_member_required`. `login_required`, `user_passes_test`, `permission_required`, `LoginView` and `LoginRequiredMixin` take `redirect_field_name` (`"next"`; `nothing` for none). `AllowAllUsersModelBackend()` lets inactive users log in (still without permissions), and `AdminPasswordChangeForm` sets someone else's password.
- Sessions (`req.session["k"] = v`) are stored where `SESSION_ENGINE` says: `:db` (default), `:cache`, `:cached_db`, `:file` (in `SESSION_FILE_PATH`) or `:signed_cookies` (the signed data itself in the cookie, so nothing on the server, but a session can't be revoked early). The session key rotates on login, and changing a password invalidates existing sessions. Sessions and `req.user` load lazily, as in Django: the store is read when a view first uses the session, and the user is looked up when `req.user` is first read (templates that don't use `user` or `perms` don't load it), so requests that don't need them cost no queries. `clearsessions` removes expired database rows and files (an engine that can't clear them is a `CommandError`, as Django's).
  - `SESSION_CACHE_ALIAS` (default `"default"`) is the cache of `:cache` and `:cached_db`; `:cached_db` logs a failing cache to `juango.contrib.sessions` and carries on with the database, as Django's.
  - `SESSION_SERIALIZER` (default `:json`) turns the data into the text the `:db`, `:cached_db`, `:file` and `:signed_cookies` engines store. A project's own is a `Juango.SessionSerializer` subtype with `Juango.session_dumps(ser, data)` (to a String) and `Juango.session_loads(ser, text)` (to a Dict); text it can't read is an empty session.
  - A project's own engine (Django's SessionStore class) is a `Juango.SessionEngine` subtype, given as `SESSION_ENGINE = MyEngine()`, with `Juango.session_load(e, key)` (the data, or `nothing`), `Juango.session_save!(e, session, must_create)` (throwing `Juango.SessionInterrupted()` when an existing session's stored copy is gone), `Juango.session_delete!(e, key)` and, optionally, `session_exists`, `session_clear_expired!` (for `clearsessions`) and `session_cookie_age`.
  - To extend the database engine (Django's "extending database-backed session engines"), give a model that extends `Juango.AbstractBaseSession` (`session_key`, `session_data`, `expire_date`) to a `Juango.DatabaseSessionEngine` subtype:

    ```julia
    @model struct CustomSession <: Juango.AbstractBaseSession
        account_id = IntegerField(null = true, db_index = true)
    end
    struct AccountSessions <: Juango.DatabaseSessionEngine end
    Juango.session_model(::AccountSessions) = CustomSession
    Juango.session_model_fields(::AccountSessions, data) = (account_id = get(data, "_auth_user_id", nothing),)   # set on every save
    configure!(SESSION_ENGINE = AccountSessions())
    ```

    `Juango.session_uses_cache(::AccountSessions) = true` puts the cache in front of it, as `:cached_db`. `Juango.get_decoded(row)` reads a stored row's data.
- CSRF protection on every method except GET, HEAD, OPTIONS and TRACE: `{% csrf_token %}` or an `X-CSRFToken` header. Mark exceptions with `csrf_exempt(view)`. The token (and its cookie) is only created when a page uses it.
  - Settings as Django's: `CSRF_HEADER_NAME`, `CSRF_COOKIE_NAME`/`_AGE`/`_DOMAIN`/`_PATH`/`_SECURE`/`_HTTPONLY`/`_SAMESITE`, `CSRF_USE_SESSIONS` (the secret in the session, no cookie) and `CSRF_FAILURE_VIEW` (a view `(req; reason)` for the 403). Without a failure view, the project's `403_csrf.html` is used if it exists (`CSRF_FAILURE_TEMPLATE_NAME`), with Django's context. Otherwise the built-in page is shown. Both explain a missing Referer or cookie, and with DEBUG they give the reason and help.
  - Pages get a masked form of the token, different on every render, so response compression can't leak it (BREACH). The cookie's plain value is accepted too, for JavaScript that reads it.
  - As in Django, a browser's `Origin` must match the request's scheme and host, or be in `CSRF_TRUSTED_ORIGINS`, where `https://*.example.com` trusts every subdomain. Over HTTPS without an `Origin`, the `Referer` must be this host, a trusted origin's, or one under `CSRF_COOKIE_DOMAIN`.
  - Over HTTPS without an `Origin`, the `Referer` must be an https URL of this site.
- `url_has_allowed_host_and_scheme(url, hosts)` says whether a redirect target (a `next` parameter, say) stays on the site. The login and logout views and `set_language` use it, and it refuses what browsers would read as another site (`//evil`, `/\evil`, `https:evil`). `safe_next(req, fallback)` does the whole check for a "go back" view, the way LoginView does: `redirect(safe_next(req, "/"))` follows the `next` parameter only when it stays on this host (`get_host(req)`), and on HTTPS when the request was.
- Forms: `AuthenticationForm`, `UserCreationForm` (username, two passwords checked against `AUTH_PASSWORD_VALIDATORS`; `save!` hashes the password), `UserChangeForm` (every field but the password; `Juango.password_summary(user)` describes the stored hash safely), `PasswordChangeForm`, `SetPasswordForm`, `PasswordResetForm`, `AdminPasswordChangeForm`. The admin's "add user" page uses `UserCreationForm`, then opens the user's change page.
- One-time messages: `message!(req, :success, "Saved")`, rendered with `{% for m in messages %}<p class="{{ m.tags }}">{{ m }}</p>{% endfor %}`.
  - Levels are numbers as in Django (debug 10, info 20, success 25, warning 30, error 40). Custom levels are other numbers, named by `MESSAGE_TAGS`, which can also rename the built-in ones (`Dict(40 => "danger")`). `MESSAGE_LEVEL` drops lower ones. Templates get `DEFAULT_MESSAGE_LEVELS` (`{% if m.level == DEFAULT_MESSAGE_LEVELS.ERROR %}`).
  - `extra_tags = "..."` joins `m.tags`. A `format_html`/`mark_safe` message renders as HTML. `peek_messages(req)` reads them without using them up. `using Juango.Messages` gives `success!(req, msg)` and the other shortcuts, plus `set_level!`.
  - `MESSAGE_STORAGE`: `:session` (the default), `:cookie` (a signed cookie, no session needed), `:fallback` (the cookie while they fit, then the session) or a project's own storage. The cookie storages and a project's own need `MessageMiddleware`, and `manage.jl check` says so. The messages cookie takes the session cookie's domain, Secure, HttpOnly and SameSite settings, as Django's.
  - A project's own storage (Django's `BaseStorage` subclass) is a `Juango.MessageStorage` subtype, given as `MESSAGE_STORAGE = MyStorage()`, with `Juango.message_storage_load(st, req)` (the stored `Juango.Message`s) and `Juango.message_storage_store!(st, req, resp, msgs)` (keep `msgs`, the ones still to show; empty when none are left), which `MessageMiddleware` calls when the request read its messages or added some. `Juango.message_dict(m)` and `Juango.message_from_dict(d)` convert a message to a JSON-ready Dict and back.
  - An empty message is ignored. Without its storage (no SessionMiddleware, or no MessageMiddleware for the cookie storages) `message!` throws `MessageFailure`, or with `fail_silently = true` does nothing.

#### Passwords

- **Hashers.** `PASSWORD_HASHERS` lists the accepted hashers; the first hashes new passwords. The default is Django's list: `PBKDF2Hasher()` (1,200,000 iterations, `PASSWORD_ITERATIONS`, as Django 6.0; about 0.1 s per login), `PBKDF2SHA1Hasher()`, `Argon2Hasher()`, `BCryptSHA256Hasher()` and `ScryptPasswordHasher()`, in Django's formats; PBKDF2, scrypt and Argon2 are OpenSSL's (OpenSSL_jll; Argon2's lanes run on OpenSSL's threads, as argon2-cffi's), bcrypt is Julia's, so hashes move between the two frameworks (`BCryptHasher()` is there too). A password stored with another hasher, fewer iterations or a weak salt is re-hashed when the user next logs in.
- **Validators.** `AUTH_PASSWORD_VALIDATORS` (default: `MinimumLengthValidator()` and `NumericPasswordValidator()`) also offers `CommonPasswordValidator()` (Django's list of 20,000 common passwords, or `path = "file"`, plain or `.gz`) and `UserAttributeSimilarityValidator()`. `validate_password(pw; user)` returns the messages; the password reset, password change and `createsuperuser` use them. A validator of your own is any value with a method `Juango.password_error(v, password, user)` returning a message or `nothing`.
- **Changing passwords.** `auth_urls()` includes `password_change/` and `password_change/done/` (`PasswordChangeView`, `PasswordChangeDoneView`). The user stays logged in; their other sessions end. Call `update_session_auth_hash!(req, user)` after changing a password in your own views.
- **The auth views' options** are Django's. `LoginView`, `LogoutView`, `PasswordChangeView`, `PasswordChangeDoneView`, `PasswordResetView`, `PasswordResetDoneView`, `PasswordResetConfirmView` and `PasswordResetCompleteView` take `template_name` (or `template`) and `extra_context` (a Dict, or a function of the request returning one), and their templates get Django's `title` (the login and logout pages `site` and `site_name`). `LoginView` takes `authentication_form` (or `form_class`). The password views take `form_class`: `PasswordChangeForm(user, data)` and `SetPasswordForm(user, data)` by default, `PasswordResetForm(data)` for the reset. `PasswordResetView` also takes `email_template_name`, `subject_template_name`, `html_email_template_name` (sends an HTML version too), `from_email`, `extra_email_context` and `token_generator`; `PasswordResetConfirmView` takes `token_generator`, `post_reset_login`, `post_reset_login_backend` and `reset_url_token`. `logout_then_login(req; login_url)` logs out and goes to the login page. As in Django, the login, password change and password reset confirm views, and the admin's user add, user password and password change pages, mark their password fields with `sensitive_post_parameters`, so error reports mask them.
- **Password forms given the user** work as Django's: `SetPasswordForm(user, data)`, `PasswordChangeForm(user, data)` (checks the old password) and `AdminPasswordChangeForm(user, data)` run the validators for that user, and `save!(form)` sets the password and saves the user. `save!(PasswordResetForm(data); request, domain_override, use_https, token_generator, from_email, email_template_name, html_email_template_name, extra_email_context)` sends the reset emails, as Django's `form.save()`, to `password_reset_users(email)`. Tokens come from `PasswordResetTokenGenerator(; secret, secret_fallbacks, key_salt, timeout)` (`default_token_generator`), with `make_token(g, user)` and `check_token(g, user, token)`. A generator of your own is any value with those two methods.

#### Custom user model

Extend `AbstractUser` (or `AbstractBaseUser`, below) and name it in `AUTH_USER_MODEL`, best before the first `migrate` (a new project should start with one, even an empty one, so it can grow fields later):

```julia
@model struct Member <: AbstractUser
    phone = CharField(max_length = 20, blank = true)
    Meta(app_label = "accounts")
end
Juango.username_field(::Type{Member}) = :email      # log in with the email (default :username)
configure!(AUTH_USER_MODEL = "accounts.Member")     # or Member

@model struct Order
    customer = ForeignKey(USER_MODEL, on_delete = :CASCADE)   # follows AUTH_USER_MODEL
end
```

`get_user_model()` returns it, and `create_user`, `authenticate`, sessions, permissions, password reset, the admin and `createsuperuser` all use it. The admin registers the user admin for whichever model `AUTH_USER_MODEL` names, even when settings.jl runs after urls.jl; `Admin.register_user_model!(Member; list_display = [...])` changes its options. Migrations record `ForeignKey(USER_MODEL)` references as swappable, so an app's migrations work whichever user model a project picks. Only the chosen user model has a table: Juango's `User` drops out of content types, permissions and reverse relations when it's swapped. The auth app's migration then skips `auth_user` and its join tables, as Django does.

**Without AbstractUser's fields.** As in Django, a user model can start from `AbstractBaseUser` (only `password` and `last_login`) and choose its own fields, adding `Meta(mixins = [PermissionsMixin])` for `is_superuser`, `groups` and `user_permissions`. (`AbstractUser` is `AbstractBaseUser` with `PermissionsMixin`, and the username, names, email, staff and active flags and date joined.) Django's class attributes are methods for its type:

```julia
@model struct Customer <: AbstractBaseUser
    email = EmailField(unique = true)
    date_of_birth = DateField()
    is_active = BooleanField(default = true)
    is_admin = BooleanField(default = false)
    Meta(app_label = "accounts")
end
Juango.username_field(::Type{Customer}) = :email                 # USERNAME_FIELD
Juango.required_fields(::Type{Customer}) = (:date_of_birth,)    # REQUIRED_FIELDS (createsuperuser asks for them)
Juango.get_email_field_name(::Type{Customer}) = :email          # EMAIL_FIELD (password reset, tokens)
Juango.user_is_staff(u::Customer) = u.is_admin                  # Django's is_staff property
Juango.has_perm(u::Customer, perm::AbstractString; obj = nothing) = u.is_admin
Juango.has_module_perms(u::Customer, app::AbstractString) = u.is_admin
Juango.create_superuser(::Type{Customer}, email, password = nothing; kw...) =   # its manager's create_superuser
    (u = create_user(Customer, email, nothing, password; kw...); u.is_admin = true; save!(u))
```

Juango reads `is_active`, `is_staff` and `is_superuser` through `user_is_active(u)`, `user_is_staff(u)` and `user_is_superuser(u)`. A model without the field is active, not staff and not a superuser, as Django's AbstractBaseUser. ModelBackend, `authenticate` with the `username_field` as the credential, the login, password change and password reset views and forms, `createsuperuser`, sessions and the admin's access checks all work with such a model. Without PermissionsMixin, ModelBackend grants no permissions, so define `has_perm` and `has_module_perms` for the type, as Django's custom users do. `UserCreationForm(data; fields = [...])` needs the fields listed when the model has more required ones. Limits: Juango has no properties, so code that reads `user.is_staff` directly (JuangoREST's `IsAdminUser`, your own) needs the field or `user_is_staff`. The user's `id` is its primary key.

**Switching later**, with users in the database, is supported (Django leaves you to hand-write it):

1. Write the new model and run `makemigrations` and `migrate` with the old one still in `AUTH_USER_MODEL`, so its tables exist, empty.
2. `manage.jl swap_user_model accounts.Member` (`--dry-run` prints the plan) copies the users with their ids, their groups and permissions, moves every foreign key that points at the old user table (the admin's log and your models) to the new one, and moves the id sequence on, in one transaction where the database allows.
3. Set `AUTH_USER_MODEL = "accounts.Member"`. Sessions stay valid, since the ids are the same. The old table is left alone; drop it with a migration when you're sure.

If `AUTH_USER_MODEL` is switched without moving the users, the `auth.W020` check says so. As in Django, `manage.jl check` also reports a user model whose `username_field` isn't unique (auth.E003, or the warning auth.W004 when there are other backends) or is one of its `required_fields` (auth.E002). It reports permission names and codenames that are too long for their columns (auth.E007, E008, E011, E012), and custom permissions that repeat a built-in or another custom one (auth.E005, E006).

#### Authentication backends

`AUTHENTICATION_BACKENDS` (default `[ModelBackend()]`) decides who can log in and what they may do. A backend is any value whose type has methods of some of these functions. Each returns `nothing` when it has no opinion:

```julia
struct TokenBackend end
Juango.backend_authenticate(::TokenBackend, req; token = nothing, kw...) =
    token === nothing ? nothing : first(filter(objects(get_user_model()); api_token = token))
Juango.backend_get_user(::TokenBackend, id) = first(filter(objects(get_user_model()); id = id))
Juango.backend_has_perm(::TokenBackend, user, perm, obj) =          # object-level permissions
    obj isa Post && obj.author_id == user.id ? true : nothing
configure!(AUTHENTICATION_BACKENDS = [ModelBackend(), TokenBackend()])

authenticate(req; token = "...")                 # each backend in turn; the first user wins
has_perm(user, "blog.change_post"; obj = post)   # true if any backend says so
```

The other hooks are `backend_get_user_permissions`, `backend_get_group_permissions`, `backend_get_all_permissions` (each `(b, user, obj)`, giving a set of `"app.codename"` strings), `backend_has_module_perms(b, user, app_label)` and `backend_with_perm(b, perm; is_active, include_superusers, obj)`. As in Django, every backend is asked about anonymous and inactive users too, so a backend of your own may grant them permissions. `ModelBackend` gives them none.

The session remembers which backend logged a user in. If that backend is removed from the settings, the user is logged out. With several backends, `login!(req, user)` needs `backend =` (a backend or its name, like `"Juango.ModelBackend"`) unless `authenticate` returned the user. A backend whose `backend_authenticate` method doesn't take the credentials given is skipped. Throwing `PermissionDenied` stops the search: from `backend_authenticate` nobody logs in, and from `backend_has_perm` the answer is no. `ModelBackend` checks the password and gives users their own and their groups' permissions, with no per-object rules. `AllowAllUsersModelBackend` also lets inactive users log in. Active superusers have every permission.

`with_perm("blog.change_post")` is the users who have a permission, as Django's `User.objects.with_perm`: those granted it directly or through a group, plus the superusers. Pass `include_superusers = false` to leave out the superusers, and `is_active = false` or `nothing` for inactive users.

- **Object permissions in views.** Generic views check them with `UpdateView(Post; object_permission_required = "blog.change_post", login_required = true)`, which asks `has_perm(user, perm; obj = the_object)` once the object is loaded and answers 403 if the user lacks the permission.
- **Per-object permissions stored in the database** (django-guardian). Add `"juango.guardian"` to `INSTALLED_APPS` (then migrate) and `ObjectPermissionBackend()` to `AUTHENTICATION_BACKENDS`. Then `assign_perm("change_plate", alice, plate)` lets alice change that plate and no other, and `has_perm(alice, "lab.change_plate"; obj = plate)` is true. The views and checks above use this too.
  - **Grants:** a user or a group, one object, a queryset or list of them, or (without an object) the model-wide permission. `remove_perm` takes a grant back.
  - **Queries:** `get_perms(user, obj)` gives the codenames, the user's own and their groups'. `get_objects_for_user(alice, "lab.change_plate")` is a QuerySet of what she may change (`any_perm`, `use_groups`, `with_superuser`, `accept_global_perms`). `get_users_with_perms(obj; attach_perms = true)` and `get_groups_with_perms` answer the reverse question.
  - **Lists:** `ObjectPermissionChecker(user)` with `prefetch_perms!(checker, rows)` checks a whole page of rows in two queries.
  - **Templates:** `{% load guardian_tags %}{% get_obj_perms user for plate as "perms" %}`.
  - **Separate from model-wide permissions,** as Django's and guardian's. ModelBackend doesn't answer object checks, so a user with `lab.change_plate` for every plate gets false from `has_perm(user, "lab.change_plate"; obj = plate)`. Check without `obj` for that. `get_objects_for_user` counts a model-wide permission for every object unless `accept_global_perms = false`.
  - **Who has what:** active superusers have everything; inactive users nothing. Anonymous visitors have what the anonymous user has: `get_anonymous_user()`, the user named `ANONYMOUS_USER_NAME` (`"AnonymousUser"`) that `migrate` creates. `assign_perm("view_post", AnonymousUser(), post)` assigns to it; `ANONYMOUS_USER_NAME = nothing` turns it off.
  - **Groups and models:** `get_objects_for_group(group, perms)` (its model-wide `group.permissions` count unless `accept_global_perms = false`), `get_perms_for_model(Post)` (the Permissions), `get_identity(user_or_group)`.
  - **Views:** `permission_required("blog.change_post", (Post, "slug", "slug"))(view)` (or `guardian_permission_required`) checks the permission for the object the URL names (`get_object_or_404(Post; slug = kw[:slug])`); refused, the login page, or 403 / 404 with `return_403` / `return_404` (`permission_required_or_403`, `permission_required_or_404`), rendered from `GUARDIAN_TEMPLATE_403` with `GUARDIAN_RENDER_403` or raised with `GUARDIAN_RAISE_403` (likewise 404). `accept_global_perms = true` accepts the model-wide permission. `ListView(Post; PermissionListMixin("blog.view_post")...)` lists only the permitted objects.
  - **Forms:** `UserObjectPermissionsForm(user, obj; data)` and `GroupObjectPermissionsForm(group, obj; data)` have one `permissions` field; `save_obj_perms!(form)` assigns the chosen permissions and removes the rest.
  - **The admin:** `GuardedModelAdmin(Post; options...)` registers the model with an "Object permissions" page for each object (the users and groups with permissions, and a page to change each one's). `user_can_access_owned_objects_only`, `user_can_access_owned_by_group_objects_only` and `user_can_access_permitted_objects_only` limit what staff see; `check_object_permissions = true` lets an object's permissions count in the admin's checks; `reinforced = true` also asks for guardian's own permissions (ReinforcedGuardedModelAdmin). `GuardedInlineAdminMixin(Admin.StackedInline(Profile))` is an inline whose add/view/change/delete checks ask for its model's permission for the object the admin gives them (the permission itself without one), so object permissions count.
  - **Direct foreign keys:** a model with `permission`, `user` (or `group`) and `content_object = ForeignKey(Post)` fields holds Post's object permissions instead of the generic tables, with a real foreign key (joins and cascades).
  - **Caching:** `GUARDIAN_AUTO_PREFETCH = true` reads all of a user's object permissions on their first check and keeps them on the user object.
  - **Orphans:** rows for deleted objects (in the generic tables) stay until `manage.jl clean_orphan_obj_perms`, because the object's key is stored as text, so there's no foreign key. Deleting a user or group deletes their rows.
- **Locking out repeated failed logins** (django-axes). Add `"juango.axes"` to `INSTALLED_APPS` (then migrate), `AxesBackend()` first in `AUTHENTICATION_BACKENDS`, and `AxesMiddleware` last in `MIDDLEWARE`. Every failed login counts against the client's IP address. After `AXES_FAILURE_LIMIT` failures (3), its logins are refused, even with the right password, and the login page answers 429.
  - **What a failure counts against:** `AXES_LOCKOUT_PARAMETERS` can name `"username"`, `"user_agent"` or a combination such as `[["username", "ip_address"]]` instead of the IP address, or be a function `(request, credentials) -> list`. `AXES_FAILURE_LIMIT` can also be a function `(request, credentials) -> number`.
  - **How long:** `AXES_COOLOFF_TIME` is a number of hours, a `Dates.Period` or a function of the request. By default (`nothing`) a lockout lasts until it's reset. A failed login during a lockout counts too and restarts the cool-off, unless `AXES_RESET_COOL_OFF_ON_FAILURE_DURING_LOCKOUT = false`. With `AXES_USE_ATTEMPT_EXPIRATION`, each attempt gets an `AccessAttemptExpiration` row and is cleaned up when it expires.
  - **Progressive lockouts:** `AXES_LOCKOUT_TIERS = [LockoutTier(3, Minute(15)), LockoutTier(6, Hour(2)), LockoutTier(10, Day(1))]` replaces `AXES_FAILURE_LIMIT` and `AXES_COOLOFF_TIME`. With it, 3 failures lock a client out for 15 minutes, 6 for 2 hours, and 10 or more for a day.
  - **The lockout page:** an `XMLHttpRequest` or JSON client gets JSON, with CORS headers for `AXES_ALLOWED_CORS_ORIGINS` (`"*"`). Otherwise `AXES_LOCKOUT_TEMPLATE` (which wins over the URL), `AXES_LOCKOUT_URL`, or `AXES_COOLOFF_MESSAGE` / `AXES_PERMALOCK_MESSAGE`. The status is `AXES_HTTP_RESPONSE_CODE` (429), with a `Retry-After` header when `AXES_ENABLE_RETRY_AFTER_HEADER` is set and there's a cool-off. The template's context has `failure_limit`, `failure_count`, `username`, `cooloff_time` (ISO 8601, `PT30M`) and `cooloff_timedelta`. `AXES_LOCKOUT_CALLABLE(req, original_response, credentials)` (or `(req, credentials)`) replaces all of that.
  - **Who is never locked out:** `AXES_WHITELIST_CALLABLE(req, credentials)`. Also `AXES_IP_WHITELIST` with `AXES_NEVER_LOCKOUT_WHITELIST`, GET requests with `AXES_NEVER_LOCKOUT_GET`, and everyone but the admin site with `AXES_ONLY_ADMIN_SITE`. `AXES_IP_BLACKLIST` is always locked out, as is everyone outside `AXES_IP_WHITELIST` with `AXES_ONLY_WHITELIST`.
  - **The client:** `AXES_CLIENT_IP_CALLABLE(req)` replaces the client address. `AXES_USERNAME_CALLABLE(req, credentials)` replaces the username, which otherwise comes from `AXES_USERNAME_FORM_FIELD` or the user model's `USERNAME_FIELD`.
  - **Other settings:** `AXES_RESET_ON_SUCCESS`, `AXES_LOCK_OUT_AT_FAILURE`, `AXES_ENABLE_ADMIN` and `AXES_ENABLED`.
  - **Where attempts are kept:** `AXES_HANDLER`. The default is `"database"`. With `"cache"`, attempts are counters in the `AXES_CACHE` cache that expire with the cool-off, and nothing goes in the database. `"dummy"` records nothing. To write your own, subtype `AxesHandler`.
  - **Records:** failures are `AccessAttempt` rows. `password`, `AXES_PASSWORD_FORM_FIELD` and `AXES_SENSITIVE_PARAMETERS` (by default `username` and `ip_address`) are starred out. Logins and logouts are `AccessLog` rows. With `AXES_ENABLE_ACCESS_FAILURE_LOG`, each failure is an `AccessFailureLog` row, keeping at most `AXES_ACCESS_FAILURE_LOG_PER_USER_LIMIT` (1000) per user. All of them show in the admin. A lockout sends `user_locked_out`.
  - **Resetting:** the commands are `manage.jl axes_reset`, `axes_reset_ip`, `axes_reset_username`, `axes_reset_ip_username`, `axes_reset_logs --age DAYS`, `axes_reset_failure_logs --age DAYS` and `axes_list_attempts`. The functions are `axes_reset(; ip, username, ip_or_username)` and `axes_reset_request(req)`.
- **Two-factor authentication** (django-otp). Add `"juango.otp"` to `INSTALLED_APPS` (then migrate) and `OTPMiddleware` after `AuthenticationMiddleware`. A user's devices make one-time tokens:
  - **The devices:** `TOTPDevice` (an authenticator app, RFC 6238: a new code every 30 s), `HOTPDevice` (RFC 4226: a counter), `StaticDevice` (single-use backup codes, `StaticToken` rows) and `EmailDevice` (a code sent by email when asked, valid for `OTP_EMAIL_TOKEN_VALIDITY` seconds).
  - **Setting up an app:** `config_url(device)` is the `otpauth://` URL the app takes, with `OTP_TOTP_ISSUER` as the account's prefix and `OTP_TOTP_IMAGE` (`OTP_HOTP_IMAGE`) as its picture. `otp_qrcode_svg(device)` is its QR code, an SVG image (Juango's QR encoder, `qr_matrix` / `qr_svg`, is pure Julia); the admin's TOTP and HOTP lists link to a page with it (not with `OTP_ADMIN_HIDE_SENSITIVE_DATA`).
  - **Email:** a code is sent at most every `OTP_EMAIL_COOLDOWN_DURATION` seconds (60; 0 turns that off; a verified code ends the wait); `OTP_EMAIL_SUBJECT` may contain `{token}`, and `OTP_EMAIL_BODY_HTML_TEMPLATE` (a template string) or `OTP_EMAIL_BODY_HTML_TEMPLATE_PATH` adds an HTML part. `generate_is_allowed(device)` says whether a code may be sent now.
  - **Device types of your own:** `register_otp_device!(SMSDevice)` for a model with `user`, `name` and `confirmed` fields and a `Juango.otp_check!(d::SMSDevice, token)` method. Fields add django-otp's mixins: `token`/`valid_until` a side channel (`generate_token!(d)`, checked for you), the throttling fields, `last_generated_timestamp` a cooldown (`Juango.otp_cooldown_duration`), `created_at`/`last_used_at` timestamps (every device has them). A `generate_challenge!(d::SMSDevice)` method makes it interactive.
  - **Failures:** `otp_verification_failed` is sent (with `user`) when a token doesn't verify in the OTP forms.
  - **Logging in:** `path("login/", OTPLoginView())` asks for the username and password, then for a device (`otp_device`, one of the user's, by its persistent id) and its token. The token is checked against that device only, as django-otp's: a token with no device chosen is refused ("Please select a device."), so a login never counts as a failure against the user's other devices. A user already logged in with only a password gets just the device and token fields (`OTPTokenForm(user, data)`; `otp_device` is a required choice). `is_verified(req)` is true for the rest of the session, and `otp_required(view)` sends everyone else to `OTP_LOGIN_URL` (else `LOGIN_URL`). With `if_configured = true`, users with no device get through. `OTPAuthenticationForm` and `OTPTokenForm` are the forms. A submit button named `otp_challenge` ("Get OTP Challenge", in the built-in templates once the password is right, `{% if form.get_user %}`) makes the chosen device, an email device say, send its code.
  - **The admin:** `otp_admin!()` lets only verified staff in. Its login page (`otp/admin/login.html`, unless the site has its own `login_template`) asks for the device and the token once the password is right, with the challenge button. The devices show in the admin, with a static device's tokens inline.
  - **Checking tokens yourself:** `verify_token!(device, token)` accepts a TOTP code from one step either side of now, once (the device follows the app's clock drift), the next few HOTP counters, a static token (used up), or an email code. `match_token(user, token)` tries each of the user's devices. Failures throttle a device for 1, 2, 4, ... seconds (`OTP_TOTP_THROTTLE_FACTOR` and the like), and `verify_is_allowed(device)` says whether it's throttled.
  - **Backup codes:** `add_static_token!(user)` or `manage.jl addstatictoken <username> [-t token]`.
- **Social login** (django-allauth's socialaccount). "Log in with Google" and the like, over OAuth2, OpenID Connect and OAuth 1.0a. Add `"juango.socialaccount"` to `INSTALLED_APPS` (then migrate) and `path("accounts/", socialaccount_urls())`:
  ```julia
  configure!(SOCIALACCOUNT_PROVIDERS = Dict(
      "google" => Dict(:APP => Dict(:client_id => "...", :secret => "...")),
      "github" => Dict(:APP => Dict(:client_id => "...", :secret => "...")),
      "openid_connect" => Dict(:APPS => [Dict(:provider_id => "keycloak", :name => "Keycloak", :client_id => "...", :secret => "...",
                                              :settings => Dict(:server_url => "https://id.example.com/realms/main"))])))
  ```
  - **Providers:** `"google"`, `"github"`, `"microsoft"` (`:TENANT`, `"common"` by default), `"gitlab"`, `"apple"` (as allauth's: the app's `client_id` is the services id (several, comma-separated, are accepted in ID tokens), `secret` the key id, `key` the team id, and `:settings => Dict(:certificate_key => "-----BEGIN PRIVATE KEY-----...")` the .p8 key, from which Juango signs the ES256 client secret for each login; the callback takes Apple's form POST and its first-login `user`), `"facebook"`, `"discord"`, `"slack"`, `"linkedin"` (OpenID Connect), `"twitter_oauth2"`, `"twitch"`, `"reddit"`, `"spotify"`, `"dropbox"`, `"bitbucket_oauth2"`, `"okta"` (`:OKTA_BASE_URL`), `"auth0"` (`:AUTH0_URL`), the OAuth 1.0a providers `"twitter"` (X's OAuth 1.0a API; `SOCIALACCOUNT_QUERY_EMAIL` asks for the email), `"tumblr"`, `"openstreetmap"` and `"discogs"` (HMAC-SHA1 signed requests; `:REQUEST_TOKEN_URL` can be set like the other endpoints, and the token and its secret are kept as a `SocialToken`), and any OpenID Connect server through `"openid_connect"` (found by its discovery document; its login URL is `/accounts/<SOCIALACCOUNT_OPENID_CONNECT_URL_PREFIX>/<provider_id>/login/`, `oidc` by default). Each entry can set `:SCOPE`, `:AUTH_PARAMS`, `:OAUTH_PKCE_ENABLED`, `:EMAIL_AUTHENTICATION` and the endpoints (`:AUTHORIZE_URL`, `:ACCESS_TOKEN_URL`, `:PROFILE_URL`, for GitHub Enterprise or a self-hosted GitLab). Apps can also be `SocialApp` rows, made in the admin. `register_provider!(SocialProvider(...))` adds a provider of your own.
  - **The flow:** a button posts to `provider_login_url("google"; next = "/after/")`. A GET shows a page to confirm first unless `SOCIALACCOUNT_LOGIN_ON_GET`, so a link can't log anyone in. The provider is sent a state, a PKCE challenge and an OpenID nonce, all kept in the session. On the way back, Juango exchanges the code for a token. It checks the ID token's RS256 signature against the provider's published keys, along with its issuer, audience, expiry and nonce, then reads the userinfo or profile endpoint. Juango does this itself; no JWT or crypto package is needed.
  - **Who logs in:** the user that `SocialAccount(provider, uid)` belongs to; their `extra_data` is refreshed each time. A new user is signed up with no usable password and a username made from what the provider says (`SOCIALACCOUNT_AUTO_SIGNUP`). When the email is already taken, or `SOCIALACCOUNT_EMAIL_REQUIRED` and there's none, they get a form at `social/signup/` instead. With `SOCIALACCOUNT_EMAIL_AUTHENTICATION`, a verified email logs in the user who has it, and with `SOCIALACCOUNT_EMAIL_AUTHENTICATION_AUTO_CONNECT` the account is connected to them too.
  - **Connecting accounts:** `?process=connect` (or `provider_login_url(key; process = "connect")`) adds an account to the logged-in user. `social/connections/` lists their accounts and removes them, but never the last way in of a user without a password.
  - **The adapter:** `SOCIALACCOUNT_ADAPTER = MyAdapter()` (a subtype of `SocialAccountAdapter`) changes the flow, as allauth's `DefaultSocialAccountAdapter`. Define any of `is_open_for_signup(a, req, sociallogin)` (false: the `signup_closed.html` page), `is_auto_signup_allowed`, `new_user`, `populate_user(a, req, sociallogin, data)`, `save_user(a, req, sociallogin, form)`, `adapter_pre_social_login(a, req, sociallogin)` (allauth's `pre_social_login`; the signal of that name is still sent), `validate_disconnect(a, account, accounts)` (throw a `ValidationError` to refuse), `get_connect_redirect_url`, `on_authentication_error`, `is_email_verified(a, provider, email)` and `can_authenticate_by_email`. Throwing `ImmediateHttpResponse(response)` from any of them answers with that response.
  - **Settings:** `SOCIALACCOUNT_EMAIL_VERIFICATION` (`"mandatory"` sends a link to an unverified email before logging in; `"none"` and `"optional"` don't), `SOCIALACCOUNT_QUERY_EMAIL` (asks for the email scope), `SOCIALACCOUNT_FORMS = Dict("signup" => (fields; data, initial, sociallogin) -> form)`, `SOCIALACCOUNT_REAUTHENTICATION_REQUIRED` (removing an account needs a login within `SOCIALACCOUNT_REAUTHENTICATION_TIMEOUT` seconds), `SOCIALACCOUNT_STR` (how an account shows) and `SOCIALACCOUNT_ONLY` (only social logins, as allauth's: `auth_urls()` then gives just `login/`, a page for the provider buttons that refuses password posts with a 403, and `logout/`; and the last social account can't be removed).
  - **Template tags:** `{% load socialaccount %}` gives `{% provider_login_url "github" process="connect" next="/x/" %}` (the page's `next` when none is given; other arguments go into the query), `{% get_providers as providers %}` and `{% get_social_accounts user as accounts %}` (by provider).
  - **Tokens and signals:** `SOCIALACCOUNT_STORE_TOKENS` keeps the access and refresh tokens as `SocialToken` rows. `pre_social_login`, `social_account_added`, `social_account_updated` and `social_account_removed` are sent as allauth's.
  - **Templates:** `socialaccount/login.html`, `signup.html`, `connections.html`, `authentication_error.html`, `login_cancelled.html`, `account_inactive.html`, `signup_closed.html` and `verification_sent.html`; override them in your own templates.
- **Rate limiting views** (django-ratelimit). `ratelimit(view; key = "ip", rate = "5/m")` counts each client's requests in the cache (`RATELIMIT_USE_CACHE`). Past the rate it throws `Ratelimited`, which is answered with a 403.
  - **Keys:** `"ip"`, `"user"`, `"user_or_ip"`, `"header:x-api-key"`, `"get:q"`, `"post:username"`, or a function `(group, req) -> value`. A request with no value for the key isn't limited.
  - **Rates:** `"100/h"`, `"20/5m"` (per five minutes), `(count, seconds)`, or a function `(group, req) -> rate`, where `nothing` means no limit (say, for staff).
  - **Options:** `method = "POST"` (or a list, or `Juango.UNSAFE`) counts only those methods. `group = "login"` makes views share their counts. `block = false` runs the view anyway with `req.meta[:limited] = true`.
  - **Checking yourself:** `is_ratelimited(req; group, key, rate, increment = true)` and `get_usage(req; ...)`, which returns `(count, limit, should_limit, time_left)`.
  - **Responses:** `RatelimitMiddleware` answers `Ratelimited` with `RATELIMIT_VIEW(req, exception)`, a 429 page for instance.
  - **Settings:** `RATELIMIT_ENABLE`, and `RATELIMIT_FAIL_OPEN` for when the cache is down (refuse by default). Behind a proxy, set `RATELIMIT_IP_META_KEY` (a header, or a function of the request). `RATELIMIT_IPV4_MASK` (32) and `RATELIMIT_IPV6_MASK` (64) count a whole network as one client.
- **Logins by a front-end server.** `RemoteUserMiddleware` (after `AuthenticationMiddleware`) with `RemoteUserBackend()` logs in the user whose name the proxy puts in the `REMOTE_USER_HEADER` header (default `Remote-User`). It creates the user on first sight unless `RemoteUserBackend(create_unknown_user = false)`, and logs them out when the header goes away. `AllowAllUsersRemoteUserBackend` lets inactive users in too. A backend of your own that subtypes `AbstractRemoteUserBackend` can define `remote_clean_username(b, name)` (to strip a realm, say) and `remote_configure_user(b, req, user; created)`. `PersistentRemoteUserMiddleware` keeps the session instead. The proxy must strip that header from clients' requests.
- **Login required everywhere.** `LoginRequiredMiddleware` (Django 5.1) sends anonymous users to `LOGIN_URL` from every view except those wrapped in `login_not_required(view)`. The login, password reset and admin views are exempt already.

### Email

```julia
send_mail("Welcome", "Hi Ann!", nothing, ["ann@example.com"]; html_message = "<p>Hi Ann!</p>")   # nothing = DEFAULT_FROM_EMAIL
msg = EmailMessage("Report", "See attached."; to = ["boss@example.com"], cc = [...], bcc = [...], reply_to = [...])
attach!(msg, "report.csv", csv_text, "text/csv")         # or attach_file(msg, "/path/report.pdf")
attach_alternative!(msg, html, "text/html")
send!(msg)
mail_admins("Disk almost full", details)          # to settings.ADMINS = [("Name", "email"), ...]
```

- **Backends.** `EMAIL_BACKEND` is `:smtp` (the default), `:console`, `:file` (`EMAIL_FILE_PATH`), `:locmem` (messages collect in `Juango.outbox`) or `:dummy`. You can also give it any function that takes a vector of messages.
- **Several mailers (`MAILERS`).** As Django 6.1's, `MAILERS` names mail configurations, each a `BACKEND` (as above, or Django's dotted path; SMTP when left out) and its `OPTIONS`; `mailer = "alias"` (Django's `using`) on `send_mail`, `send_mass_mail`, `mail_admins`, `mail_managers` and `send!` picks one, and "default" is used otherwise:

  ```julia
  configure!(MAILERS = Dict(
      "default" => Dict("BACKEND" => :smtp, "OPTIONS" => Dict("host" => "smtp.example.net", "use_tls" => true,
                                                              "username" => "app", "password" => ENV["SMTP_PASSWORD"])),
      "notifications" => Dict("BACKEND" => :console),
      "archive" => Dict("BACKEND" => :file, "OPTIONS" => Dict("file_path" => "/var/mail-archive"))))
  send_mail("Account activated", "...", nothing, [user.email]; mailer = "notifications")
  ```

  SMTP takes `host` (required), `port` (587 with `use_tls`, 465 with `use_ssl`, else 25), `username`, `password`, `use_tls` or `use_ssl`, `timeout`, `ssl_certfile`/`ssl_keyfile` and `fail_silently`; `:console` takes `stream`, `:file` `file_path` (required); a backend function gets its OPTIONS as keywords. An unknown option, a missing `host`, or both `use_tls` and `use_ssl` throw `ImproperlyConfigured` ("MAILERS['alias']: ..."), and an alias that isn't configured `MailerDoesNotExist`. `mailer` can't be combined with `connection` or `fail_silently` (an `ArgumentError`, as Django's TypeError). `mailers["alias"]` is the connection itself (`"alias" in mailers`, `get(mailers, "alias", nothing)`), and a message sent through a `:locmem` mailer records it in `msg.sent_using`. With MAILERS set, `get_connection()` is the default mailer's and `get_connection(backend)` an error; without it, "default" is EMAIL_BACKEND and the EMAIL_* settings, as before. The logging `mail_admins` handler takes `"using" => "alias"` (nothing is sent when that mailer isn't configured).
- **Inline images.** `attach!(msg, MIMEPart(bytes, "image/png"; disposition = "inline", cid = cid))` attaches a part as it is, with its Content-ID (`cid = make_msgid()`), which the HTML refers to as `<img src="cid:$(cid[2:end-1])">`; `MIMEPart` also takes `filename` and more `headers`, as Django's `attach(MIMEPart)`. `EMAIL_USE_LOCALTIME = true` writes the Date header in local time.
- **Headers.** `headers = Dict("Reply-To" => ..., "X-Tag" => ...)` adds headers; one named like a standard header (From, To, Cc, Reply-To, Subject, Date, Message-ID) takes its place, but the recipients stay `to`, `cc` and `bcc`. A header value with a newline in it throws `BadHeaderError` (header injection), also with the `:locmem` backend, so tests catch it. Display names that aren't plain ASCII are encoded (`"Ann Sürname <ann@example.com>"`). `to`, `cc`, `bcc` and `reply_to` must be lists: a single string throws an `ArgumentError`. `attach!` without a MIME type guesses it from the file name.
- **Many messages.** `send_mass_mail([(subject, body, from, [to...]), ...])` sends them over one connection (SMTP logs in once). `get_connection(:console)` picks a backend for some messages: `send!(msg; connection = conn)`, `send_messages(conn, msgs)`; `send_mail`, `mail_admins` and `mail_managers` take `connection` too.
- **SMTP** uses `EMAIL_HOST`, `EMAIL_PORT`, `EMAIL_HOST_USER`/`EMAIL_HOST_PASSWORD`, and `EMAIL_USE_TLS` (STARTTLS) or `EMAIL_USE_SSL` (setting both is an error), with the server's certificate verified against the system roots (or a MAILERS entry's OPTIONS). It logs in as Python's smtplib does: CRAM-MD5, PLAIN or LOGIN, the first the server offers in that order, trying the next when one fails; a server without SMTP AUTH is an error when a user is set. `EMAIL_SSL_CERTFILE` (a PEM certificate chain) and `EMAIL_SSL_KEYFILE` (its key; left out when the chain file has it) are a client certificate for servers that require one. `EMAIL_TIMEOUT` (seconds) limits the whole conversation.
- **Tests.** The test `Client` switches `:smtp` and `:console` to `:locmem` (EMAIL_BACKEND, and each such MAILERS entry), so tests never send real mail and can inspect `outbox`; `manage.jl test` switches every mailer.
- **Errors.** With `DEBUG = false`, unhandled errors are mailed to `ADMINS`.
- **Password reset.** `auth_urls()` now includes password reset: `password_reset/` emails a link that works once, expires after `PASSWORD_RESET_TIMEOUT` (3 days), and leads to a page for choosing a new password. The templates are in `registration/password_reset_*`, and you can override them in your own template directory.
- **Signing.** `signing_dumps(value)` / `signing_loads(s; max_age)` make tamper-proof, URL-safe tokens keyed by `SECRET_KEY`, and `sign_value`/`unsign_value` do the same for plain strings. To rotate the key, put the old one in `SECRET_KEY_FALLBACKS` (as Django): what it signed (signed cookies, password reset links, logged-in sessions) keeps working, and new signatures use the new key. `signing_dumps(value; compress = true)` zlib-compresses a long value first, and `max_age` may be a `Period` (`Minute(5)`).
  Django's `Signer` and `TimestampSigner` are there too: `s = Signer(; salt = "invites")`, then `sign(s, "ann")` and `unsign(s, signed)` (`BadSignature` if it was changed); `sign_object`/`unsign_object` for JSON values; `unsign(TimestampSigner(), signed; max_age = 3600)` throws `SignatureExpired`. They take `key`, `sep`, `algorithm` (sha1 to sha512) and `fallback_keys`.
  Signed cookies are signed by `Juango.get_cookie_signer(; salt)`: `SIGNING_BACKEND` (Django's; default `TimestampSigner`), called with `key` and `fallback_keys` (SECRET_KEY and SECRET_KEY_FALLBACKS, prefixed with "juango.http.cookies") and `salt`. A backend of your own is a type or function taking those keywords (or its dotted name), giving a value with `sign(signer, value)` and `Juango.unsign(signer, signed; max_age)` methods; `SIGNING_BACKEND = Signer` signs without a time (and `get_signed_cookie(...; max_age)` then throws an `ArgumentError`, Django's TypeError, default or not: its `unsign` takes no `max_age`). Cookies signed before `SIGNING_BACKEND` existed still read.

### Permissions and groups

`migrate` creates `add_`, `change_`, `delete_` and `view_` permissions for every model (`Meta(default_permissions = ("add", "view"))` changes that list), plus any declared with `Meta(permissions = [("publish_post", "Can publish posts")])`. Users get permissions directly or through groups:

```julia
editors = create(Group; name = "editors")
add!(editors.permissions, get(Permission; codename = "change_post"))
add!(user.groups, editors)
add!(user.user_permissions, get(Permission; codename = "publish_post"))

has_perm(user, "project.change_post")            # "<app label>.<codename>"; Juango.perm_name(Post, :change) builds it
has_perms(user, ["project.add_post", "project.change_post"])
Juango.has_module_perms(user, "project")
const edit_post = permission_required("project.change_post")(edit_post_view)   # login redirect, else 403
```

```
{% if perms.project.add_post %}<a href="{% url 'post_new' %}">New post</a>{% endif %}
{% if "project.publish_post" in perms %}...{% endif %}
```

- **Superusers and inactive users.** Active superusers have every permission, and inactive users have none.
- **Caching.** Permissions are cached on the user object, so reload the user after changing them.
- **Proxy models** get their own content type and permissions, as in Django 2.2+: `BigPlace`'s are `project.add_bigplace` and so on, under BigPlace's content type and app label (`get_for_model(BigPlace; for_concrete_model = false)`), and the admin of a proxy checks them. Juango's auth migration `0003_update_proxy_permissions` moves the permissions of proxies made before this from the concrete model's content type to the proxy's (Django's `0011_update_proxy_permissions`; `Juango.update_proxy_permissions!(reverse = true)` moves them back). When the proxy already has a permission with the same codename, nothing is moved and a warning asks you to check them.
- **Admin.** The admin follows these permissions:
  - Staff only see models they have permissions for.
  - With only `view_` permission, a user sees a read-only page.
  - Adding, changing and deleting each need the matching permission.
- **Groups in the admin.** Groups are registered in the admin, and a user's groups and permissions can be edited on their page.
- **Object-level permissions** (`has_perm(user, perm; obj)`) come from authentication backends; see Authentication backends.

### Translations and formats

```julia
gettext("Welcome"); t"Welcome"                       # into the active language
ngettext("%(n)d comment", "%(n)d comments", n) |> s -> interpolate(s, Dict("n" => n))
pgettext("month name", "May")
title = CharField(max_length = 100, verbose_name = gettext_lazy("Title"))   # translated when shown
with_language("de") do ... end

configure!(MIDDLEWARE = [..., SessionMiddleware, LocaleMiddleware, ...],
           LANGUAGE_CODE = "en", LANGUAGES = [("en", "English"), ("de", "Deutsch")],
           LOCALE_PATHS = [joinpath(BASE_DIR, "locale")])
urlpatterns = [i18n_patterns(path("about/", about; name = "about")),   # /en/about/, /de/about/
               path("i18n/", i18n_urls())]                            # POST setlang/ to switch language
```

```
{% load i18n %}
{% translate "Welcome" %}  {% translate "May" context "month name" as m %}
{% blocktranslate count n=comments|length %}{{ n }} comment{% plural %}{{ n }} comments{% endblocktranslate %}
{% get_current_language as LANGUAGE_CODE %}  {% language "de" %}...{% endlanguage %}  {% load l10n %}{{ price|localize }}
{% get_language_info for "de" as lang %}{{ lang.name_local }}      {# Deutsch; also name, name_translated, bidi #}
{% get_language_info_list for LANGUAGES as langs %}  {{ code|language_name_local }}
```

`get_language_info("pt-br")` gives the same in Julia.

`set_language` (at `i18n/setlang/`) works as Django's. A POST with `language` sets the language cookie and redirects to `next`, with its language prefix swapped. If `next` isn't safe, it goes to the Referer, then `/`. A GET changes nothing. A fetch or ajax request that doesn't accept HTML and gives no `next` gets 204. The cookie follows the `LANGUAGE_COOKIE_NAME`, `_AGE`, `_PATH`, `_DOMAIN`, `_SECURE`, `_HTTPONLY` and `_SAMESITE` settings. Juango's default age is a year; Django's cookie lasts until the browser closes.

- **Catalogues** are standard gettext files at `locale/<lang>/LC_MESSAGES/juango.po`, editable in Poedit, Weblate and similar tools.
  - `manage.jl makemessages -l de` collects strings from `.jl` files and templates and keeps existing translations, as Django's:
    - `-a` updates every locale already there, and `-x` leaves one out.
    - `-e` sets the template extensions (default `html,txt`). `-i` adds patterns to skip (with `.*`, `*~` and `CVS`, unless `--no-default-ignore`).
    - `--add-location=file` or `--no-location` shortens the `#:` references.
    - Translations of strings that are gone are kept as obsolete `#~` entries, unless `--no-obsolete`.
    - A `# Translators: ...` comment above a call (`{# Translators: ... #}` in a template) is passed to translators.
    - A new catalogue gets the language's plural rule.
    - `-d djangojs` collects the strings of JavaScript files instead (`.js`, or `-e js,mjs`: `gettext`, `ngettext`, `pgettext`, `npgettext`, `gettext_noop` and the `_lazy` forms, with string literal arguments, and `// Translators:` comments) into `juangojs.po`, which `compilemessages` compiles and `JavaScriptCatalog` serves. (`-d django` is the default; Juango's files are named `juango` and `juangojs`.)
    - Long strings (msgctxt too) are wrapped at 79 columns, as gettext's tools write them, unless `--no-wrap`; an entry's `#:` references go on one line, wrapped at 79 columns whatever `--no-wrap` says, as gettext's (other comments aren't wrapped). `--keep-pot` leaves the extracted strings in `locale/juango.pot`, and `-s`/`--symlinks` follows symbolic links to directories.
    - The same options are keywords of `makemessages(...)` in Julia (`domain`, `no_wrap`, `keep_pot`, `symlinks`, ...).
  - `manage.jl compilemessages` builds the `.mo` files, skipping up-to-date ones. It takes `-l`, `-x`, `-i`, and `-f` to include fuzzy translations. A `.po` with a BOM or a syntax error is reported.
  - Juango reads `.po` files directly too, so compiling is optional.
- **Language selection.** `LocaleMiddleware` picks the language from the URL prefix, then the `juango_language` cookie, then `Accept-Language`, then `LANGUAGE_CODE`. It also sets `Content-Language`. `Accept-Language` is parsed as Django does (`Juango.parse_accept_lang_header`: q values, a malformed header ignored, only the first 500 characters read), and a code is matched with `Juango.get_supported_language_variant` (`de-at` → `de`, `pt` → `pt-br`; `strict = true` skips other variants). `Juango.get_language_from_path("/de/about/")` gives `"de"`. Routes can be translated, as Django's `path(_("about/"), ...)`: `path(gettext_lazy("about/"), about)` matches and reverses in the active language (under `i18n_patterns`, the prefix's: `/de/ueber/`), and `Juango.translate_url("/en/about/", "de")` gives the same page's URL in another language, which `set_language` uses when it redirects. With `USE_I18N = false`, `i18n_patterns` adds no prefix. Under `i18n_patterns`, a URL without a prefix redirects to the right language, and `reverse_url` adds the active prefix (`prefix_default_language = false` leaves the default language unprefixed).
- **Formats.** Dates use translated month and day names, and the `date` filter's default format follows the language. `localize` and `number_format` use the language's decimal separator, and thousands separators too with `USE_THOUSAND_SEPARATOR`. `Juango.numberformat(x, "."; decimal_pos, grouping, thousand_sep, force_grouping)` is Django's `numberformat.format` (grouping sizes such as `(3, 2, 0)`, decimals cut rather than rounded). Right-to-left languages are `LANGUAGES_BIDI`. `Juango.get_format("DECIMAL_SEPARATOR")` (and Django's other format names) gives the active language's format, or the setting (`DECIMAL_SEPARATOR`, `THOUSAND_SEPARATOR`, `NUMBER_GROUPING`, `FIRST_DAY_OF_WEEK`, `DATE_FORMAT`...) for a language Juango has no formats for. `FORMAT_MODULE_PATH` gives a project's own formats, before Juango's, as Django's: a module (or a list of them) with a submodule per locale (`module MyFormats; module de; const DATE_FORMAT = "d.m.Y"; end; end`, locale names as Django's: `de`, `pt_BR`; a country's before its language's), or a dict (`Dict("de" => Dict("DATE_FORMAT" => "d.m.Y"))`); names of your own (`CUSTOM_DAY_FORMAT`) work too. `Juango.sanitize_separators("1.234,5")` turns a localized number into `"1234.5"`, and `Juango.localize_input(x)` writes a value as a form input shows it. Template output is plain unless you ask: `{% load l10n %}{% localize on %}{{ price }}{% endlocalize %}` (or `|localize`) shows numbers and dates in the language's format, and `|unlocalize` and `{% localize off %}` undo that (Django 5 localizes by default; see #271). Translating a `SafeString` gives a `SafeString`.
- **Built-in German.** The admin's interface and validation messages are translatable, and Juango ships a German translation (`src/assets/locale/de`). A message missing from the active language's catalogue comes from `LANGUAGE_CODE`'s, as in Django (not for English variants), then stays in English.

**In JavaScript.** Serve the active language's translations to the browser:

```julia
path("jsi18n/", Juango.JavaScriptCatalog(); name = "jsi18n")      # Juango.JSONCatalog() for the same as JSON
```

```html
<script src="{% url 'jsi18n' %}"></script>
<script>alert(interpolate(ngettext("%s item", "%s items", n), [n]))</script>
```

The script defines `gettext`, `ngettext`, `pgettext`, `npgettext`, `interpolate`, `pluralidx` and `get_format`, also under `juango.`. `JavaScriptCatalog(; prefixes = ["Cart"])` sends only msgids with those prefixes. The catalogue has the `juangojs` catalogues' messages (from `makemessages -d djangojs`), then the `juango` ones' (unlike Django's, whose JavaScriptCatalog reads only the djangojs domain), and `LANGUAGE_CODE`'s fallback translations, and `get_format` knows all of Django's format names.

### Time zones

```julia
configure!(USE_TZ = true, TIME_ZONE = "Europe/Berlin")   # startproject turns USE_TZ on
post.created                       # ZonedDateTime, in UTC
timezone_now()                     # aware "now" (auto_now fields use it)
with_timezone("Asia/Tokyo") do ... end      # or activate_timezone!(user.tz) per request
make_aware(DateTime(2024, 6, 1, 9)); make_naive(z); localtime(z)
```

```
{{ post.created }}  {{ post.created|date:"H:i T" }}      {# in the current time zone #}
{% timezone "Asia/Tokyo" %}...{% endtimezone %}  {% load tz %}{{ t|utc }}  {{ t|timezone:"America/New_York" }}  {% localtime off %}
```

- **Storage.** With `USE_TZ`, datetimes are stored in UTC: `TIMESTAMP WITH TIME ZONE` on PostgreSQL, and UTC on SQLite and MySQL. The ORM returns aware `ZonedDateTime`s (TimeZones.jl).
- **Naive values.** Naive `DateTime`s you pass in are taken as wall-clock times in the current time zone. Around a DST change, `make_aware` follows Python's zoneinfo: a time that happens twice is its first occurrence, and a time that doesn't happen is read with the offset from before the change.
- **Templates.** `{% load tz %}` gives the `localtime`, `utc` and `timezone` filters (a naive datetime is taken to be in `TIME_ZONE`; anything else, or an unknown zone, gives "") and `{% get_current_timezone as tz %}`. `{% now %}` shows the current time zone's time. `Juango.cp_tz` is Django's `tz` context processor (`TIME_ZONE`, the current zone's name); `Juango.cp_i18n` its `i18n` one (`LANGUAGES`, `LANGUAGE_CODE`, `LANGUAGE_BIDI`) and `Juango.cp_media` its `media` one (`MEDIA_URL`). Add them to `CONTEXT_PROCESSORS`; none is on by default. `with_timezone(nothing)` runs with `TIME_ZONE`.
- **Display.** Templates and forms show and read times in the current time zone: the one activated for the request (`TimezoneMiddleware` uses the session's `"juango_timezone"`), else `TIME_ZONE`. The `date` filter adds `e` (zone name), `T` (abbreviation) and `O` (offset).
- **Existing data.** To turn `USE_TZ` on for an existing database, run `manage.jl convert_naive_datetimes --from Europe/Berlin` once. It rewrites stored values as UTC and, on PostgreSQL, converts the columns. Back up first.
- **Lookups.** Date lookups such as `created__year` compare in UTC.

### Logging

Juango logs to named loggers, configured by `LOGGING` in the shape of Django's `dictConfig`:

```julia
configure!(LOGGING = Dict(
    "handlers" => Dict(
        "console" => Dict("class" => "console", "level" => "INFO", "format" => "{levelname} {name}: {message}"),
        "file" => Dict("class" => "file", "filename" => "site.log", "level" => "WARNING"),
        "mail_admins" => Dict("class" => "mail_admins", "level" => "ERROR", "filters" => ["require_debug_false"])),
    "loggers" => Dict(
        "juango.request" => Dict("handlers" => ["mail_admins", "file"], "level" => "WARNING"),
        "juango.db.backends" => Dict("handlers" => ["console"], "level" => "DEBUG", "propagate" => false)),
    "root" => Dict("handlers" => ["console"], "level" => "WARNING")))

Juango.log!("shop.payments", :info, "charged"; amount = 10)     # your own loggers
```

- **Loggers.** `juango.request` gets 5xx errors (with the exception) and 4xx warnings. `juango.server` gets runserver's access log (Django's `django.server`): INFO, WARNING for 4xx, ERROR for 5xx, with `status_code`, `request` and `server_time`. `juango.template` gets each variable a template can't resolve, at DEBUG (`Exception while resolving variable 'author' in template 'blog/post.html'.`, as Django's `django.template`). `juango.db.backends` gets each SQL statement with its duration, at DEBUG level, and `juango.db.backends.schema` each schema statement migrations and `sync_models!` run (`sql`, `params`). `juango.security.*` gets CSRF failures and disallowed hosts. Records pass up the dotted names to the root, unless a logger has `"propagate" => false`.
- **Handlers.** `julia` (Julia's logging), `console` (`"stream"`, also `"ext://sys.stdout"`), `file`, `rotating_file` (`"filename"`, `"maxBytes"`, `"backupCount"`: past `maxBytes` the file becomes `site.log.1`, the older ones `.2`, ... up to `backupCount`, as Python's RotatingFileHandler), `null`, `mail_admins` (`"using" => "alias"` for a MAILERS mailer) and `memory` (keeps `handler.records`; useful in tests). Python's and Django's class paths work too (`"logging.handlers.RotatingFileHandler"`, `"logging.StreamHandler"`, `"logging.FileHandler"`, `"logging.NullHandler"`, `"django.utils.log.AdminEmailHandler"`). You can also put a handler value of your own as the `"class"`, with a method `Juango.emit(handler, record, formatter)` (`Juango.format_record(formatter, record)` gives the line).
- **Formatters.** `"formatters" => Dict("verbose" => Dict("format" => "%(asctime)s %(levelname)-8s %(name)s %(message)s", "style" => "%", "datefmt" => "%Y-%m-%d %H:%M"))` and a handler's `"formatter" => "verbose"`, as dictConfig's; `"style"` is `"{"` (the default: `{levelname} {message}`, `{name!r}`, `{levelname:<8}`), `"%"` or `"$"`. Fields: `asctime`, `levelname`, `levelno`, `name`, `message`, `created`, `msecs`, `process`, `thread` and the record's data (`status_code`, `sql`, ...). `"()" => "server"` (or `"django.utils.log.ServerFormatter"`) is runserver's, coloring the message by status code and adding `server_time`; `"()" => f` makes the line with a function of the record. A handler's own `"format"` still works.
- **Default.** Without `LOGGING`, errors go to Julia's logger, a 500 is mailed to `ADMINS` when `DEBUG` is false, and `juango.server` writes `[21/Dec/2026 10:20:30] "GET / HTTP/1.1" 200 1234` to stderr. `LOGGING` replaces this configuration, as dictConfig's `"disable_existing_loggers"` (true by default) does: with `"disable_existing_loggers" => false` the default loggers it doesn't name (`juango.server`, `juango.request`) and the root, when it sets none, are kept, as Django applies its DEFAULT_LOGGING first.

### Signals

```julia
function on_post_saved(sender; instance, created, kw...)       # always accept kw...
    created && send_mail("New post", instance.title, nothing, ["editor@example.com"])
end
connect!(post_save, on_post_saved; sender = Post)

receiver(post_delete; sender = Post) do sender, args              # do-block: arguments as a NamedTuple
    cache_delete("post:$(args.instance.id)")
end

const order_placed = Signal("order_placed")                      # your own signals
send(order_placed, Order; order = o)                             # send_robust collects exceptions instead (and logs them to juango.dispatch)
```

- **Built-in signals:**
  - `pre_save` and `post_save` (`instance`, `created`, `update_fields`, and `raw`: true when `loaddata` saves the object)
  - `pre_delete` and `post_delete` (`instance`, also sent for cascaded deletes; `origin`, the object or queryset whose `delete!` started it)
  - `m2m_changed` (`action`, `instance`, `model`, `pk_set`, `reverse`, `raw` (true while loading a fixture); the sender is the join model, `through(Post, :tags)`)
  - `post_write`, which Django lacks: after every write, bulk ones included (`save!`, `update!`, `bulk_create`, `bulk_update`, deletes and cascades, many-to-many changes), with `action` (`:insert`, `:update`, `:delete`, `:m2m`), `via`, the rows' `ids`, the `fields` written and the `instances` when the write had them. It's the one hook an audit log or undo needs.
  - `request_started` and `request_finished`
  - `user_logged_in`, `user_logged_out` and `user_login_failed` (without the password)
  - `pre_migrate` and `post_migrate`, once per app around `migrate` (the sender is the app label; `app_label`, `database`, `plan`, and `apps` for historical models). Juango's content types, permissions and default site are created by `post_migrate` receivers for "contenttypes", "auth" and "sites", which run before other apps'.
- **Filtering.** `sender` limits a receiver to one model (or other sender). `dispatch_uid` identifies a receiver for `disconnect!`. `receiver([sig1, sig2]) do ... end` connects one do-block to several signals.
- **What doesn't send.** Bulk `update!` doesn't send `pre_save`/`post_save`, as in Django (it sends `post_write`).
- **When to use them.** To change a model's own behaviour, overriding `save!` (as the blog example does) is usually clearer. Signals are for code that lives elsewhere, such as caches, search indexes and notifications.

### Caching

```julia
cache_set("greeting", "hi"; timeout = 60)          # seconds; nothing = for ever, 0 = don't store
cache_get("greeting", "default")
get_or_set("stats", () -> expensive(); timeout = 300)
Juango.incr("hits"); cache_add(k, v); cache_delete(k); cache_get_many(keys); Juango.incr_version("menu")
cache_touch(k; timeout = 600); cache_delete_many(keys); Juango.decr_version("menu")
const home = cache_page(home_view; timeout = 60)   # whole GET responses, keyed by URL, Vary headers and language
```

```
{% cache 600 "sidebar" user.id %} ...expensive fragment... {% endcache %}
```

`cache_delete(make_template_fragment_key("sidebar", [user.id]))` drops one such fragment when its data changes. Fragments go to the `"template_fragments"` cache if `CACHES` has one, else to `"default"`; a last `using="name"` picks another (an unknown name raises `TemplateSyntaxError`).

- **Backends.** `CACHES` names one or more caches: `Dict("default" => Dict(:backend => :locmem, :max_entries => 1000, :timeout => 300))`. The backends are:
  - `:locmem` (per process, LRU; caches given the same `:location` share one store, as Django's)
  - `:db` (run `manage.jl createcachetable`; culled at `:max_entries`, default 300)
  - `:redis` (`:location => "redis://host:6379/0"`, using a small built-in client). The URL is redis-py's: `redis://[[username]:password@]host[:port][/db]`, with an ACL user name if there is one, and `rediss://` for TLS (the certificate is checked against the system's CAs; `:options => Dict(:ssl_ca_certs => "ca.pem")` names others, `:ssl_cert_reqs => "none"` skips the check, and `:ssl_certfile`/`:ssl_keyfile` give a client certificate). `:options` can also set `:db`, `:username` and `:password`. Several servers (a vector, or a string separated by `,` or `;`) are a leader and its replicas, as Django's: writes go to the first, reads to one of the others.
  - `:memcached` (`:location => "127.0.0.1:11211"`, also built in). Several servers (a vector, or a string separated by `,` or `;`) share the keys: each key always goes to the same one, by its hash.
  - `:file` (`:location => "/var/tmp/cache"`, one file per key, culled at `:max_entries`)
  - `:dummy`
  - a project's own backend (Django's custom `BACKEND`): `:backend => MyCache`, a subtype of `Juango.CacheBackend` with a `conf::Juango.CacheConfig` field, made with `MyCache(conf, options)` (`options` is the whole `CACHES` entry), and with `Juango.raw_get(c, key)` (`(found, value)`), `Juango.raw_set(c, key, value, expires)` (a Unix time, or `nothing`), `Juango.raw_delete(c, key)` (whether it was there) and `Juango.raw_clear(c)`. `Juango.close_cache(c)` is called when the settings change, and a `Juango.make_key(c, key, version)` method replaces the stored key (prefix, version, and hashing what memcached couldn't take). It can wrap a built-in cache made with `Juango.make_cache(Dict(:backend => :locmem))`.

  Use another cache with `cache_name = "shared"`. `:locmem` stores copies of the values. Each cache also takes `:key_prefix`, `:version`, `:cull_frequency` (a full `:locmem`, `:file` or `:db` cache drops 1/3 of its entries by default; 0 empties it) and `:key_function` (`(key, prefix, version) -> stored key`), as Django's `KEY_PREFIX`, `VERSION`, `CULL_FREQUENCY` and `KEY_FUNCTION`.
- **What `:db`, `:redis`, `:memcached` and `:file` store.** They store JSON with type tags, so a value comes back equal and with the same type, and reading an entry never runs code. That covers `nothing`, booleans, numbers (including `BigInt`, `Rational`, `NaN`), strings, symbols, chars, dates and times (with time zones), UUIDs, `SafeString`, byte vectors, vectors, dicts, tuples, named tuples, pairs, sets, model instances and `HttpResponse`s (so `cache_page` works). Vectors, dicts and sets keep simple element types (`Vector{Int}`, `Dict{String,Date}`); nested containers come back with `Any`. Storing anything else raises `Juango.CacheSerializationError`.

  `:serializer => :serialization` in a cache's settings uses Julia's `Serialization` instead, which stores any value. Like Django's pickle, it lets anyone who can write to the cache store (the Redis server, the cache table) make the reader construct arbitrary objects, which can lead to running code. It also can't be read by another Julia version. An entry that can't be read counts as a miss and is deleted.
- **Page caching.** `cache_page` and the per-site `CacheMiddleware` key a page as Django's: its URL, the values of the request headers its response's `Vary` names (an htmx partial and the whole page, `Accept-Encoding`, ...), and the language (with `USE_I18N`) and time zone (with `USE_TZ`). `Juango.learn_cache_key(req, resp)` records a URL's `Vary` headers and `Juango.get_cache_key(req)` gives a request's key (`nothing` until a response was learned). The middleware uses the `CACHE_MIDDLEWARE_ALIAS` cache (default `"default"`), `CACHE_MIDDLEWARE_KEY_PREFIX` and `CACHE_MIDDLEWARE_SECONDS` (a response's own `max-age` wins; `max-age=0` isn't stored); `cache_page(view; timeout, key_prefix, cache_name)` has its own. Stored responses get `Expires` and `Cache-Control: max-age`. `CacheMiddleware` near the start of `MIDDLEWARE` works on its own (in front of `LocaleMiddleware` it keys on the language that middleware will choose); Django's pair, `UpdateCacheMiddleware` first and `FetchFromCacheMiddleware` last, works too. Responses that set cookies, vary on `Cookie` or `*`, or are `private`, `no-cache` or `no-store` aren't stored, and requests with a session cookie or an `Authorization` header neither get a cached page nor leave one, so per-user pages aren't shared.
- **Templates.** Templates are read once and cached when `DEBUG` is off. With `DEBUG` on, they're read again when their files change, as Django's cached loader does. `TEMPLATE_CACHE_CHECK_MTIME = true` or `false` overrides that. With `DEBUG` off, each template is also compiled into a Julia function: text, `{% if %}`, `{% for %}` and `{{ variables|filters }}` become plain Julia code, which renders about twice as fast as interpreting the parsed nodes. Other tags (custom ones included) are called as they are. Compiling takes tens to hundreds of milliseconds per template, so it happens in a background task after a template's first render, and the template is interpreted until its function is ready; no request waits for it. `TEMPLATE_COMPILE = true` or `false` overrides the default, and `TEMPLATE_COMPILE = :eager` compiles on the first render instead.
- **Sessions.** `SESSION_ENGINE = :cache` keeps sessions in the cache only, and `:cached_db` puts the cache in front of the database (the `SESSION_CACHE_ALIAS` cache, default `"default"`). The default is `:db`.

### Background tasks

```julia
@background function send_welcome(user_id; greeting = "Hi")      # @background queue_name = "mail" priority = 5 function ...
    u = get(User; id = user_id)
    send_mail("Welcome", "$greeting $(u.username)", "site@example.com", [u.email])
end

r = enqueue(send_welcome, user.id; greeting = "Hello")          # a TaskResult: r.status, r.return_value, r.error
```

`TASKS` picks the backend: `:immediate` (the default) runs the task at once (`configure!(TASKS = :database)` is short for Django's `TASKS = Dict("default" => Dict("backend" => :database))`, which also takes several aliases). `:dummy` only records it (`dummy_results()`, for tests). `:database` (add `"juango.tasks"` to `INSTALLED_APPS`) stores it for `manage.jl db_worker` to run, with `run_after`, priorities and queues; arguments must be JSON-friendly, and `get_result(id)` / `refresh!(result)` read the outcome. Several workers can run at once on PostgreSQL and MySQL. Calling the function directly still just runs it.

This follows Django 6's `django.tasks`. `using_task(send_welcome; priority = 10, queue_name = "mail", run_after = t, backend = "other")` is Django's `Task.using`. It returns a copy of the task, checked against its backend (`InvalidTask` for a priority outside -100..100 or one the backend can't honour, a queue not in the backend's `QUEUES`, or a `run_after` it can't delay to). `r.status == TaskResultStatus.SUCCESSFUL`, `r.is_finished`, `r.attempts` and `r.errors` (`TaskError`s; `exception_class(r.errors[1])` is the exception's type) describe the outcome, and `get_result(task, id)` finds a result again. `@background takes_context = true function f(context, ...)` gets a `TaskContext` first (`context.task_result`, `context.attempt`). The signals `task_enqueued`, `task_started` and `task_finished` fire with `task_result`, and `juango.tasks` logs each step. `TASKS` entries take Django's keys too (`"BACKEND"`, `"QUEUES"`, `"OPTIONS"`), and a backend of your own is a `TaskBackend` subtype (see its docstring). As Django's, on every backend: arguments and return values must be JSON (a tuple arrives as a vector, a Symbol as a string; a `DateTime` is refused), `r.return_value` throws until the task has succeeded (check `r.status` first), `run_after` must be aware when `USE_TZ` is on, and a backend without `QUEUES` takes only `"default"` (`"QUEUES" => []` takes any).

### Sitemaps

```julia
sitemaps = Dict(
    "posts" => Sitemap(() -> filter(Post; published = true); lastmod = :updated, changefreq = "weekly", priority = 0.6),
    "pages" => Sitemap(["blog:list", "about"]; location = name -> reverse_url(name)),
)
urlpatterns = [..., sitemap_urls(sitemaps)...]
```

`/sitemap.xml` is a sitemap index that points at `/sitemap-posts.xml` and `/sitemap-pages.xml`. With a single section, it is that section's urlset. `items` is a collection, a QuerySet or a function returning one. `location`, `lastmod`, `changefreq` and `priority` are each a value, a function of the item, or a field name. Without a `location`, models use `get_absolute_url` and strings are taken as URLs. URLs become absolute with the request's host (set `protocol = "https"` to force a scheme). Sections larger than `limit` (50,000) are split into pages (`?p=2`), and the index lists each page. As in Django, a urlset's `<lastmod>` is the date, an index's is the full time, and the response's `Last-Modified` is the latest `lastmod` when every item has one. An index lists each section's latest `lastmod` (none when an item has none) on every page of it, and its `Last-Modified` is the latest of those when every section has one. For entries that aren't one per item, give `urls = (item, req) -> entries`: each entry has a `location` and optionally `lastmod`, `changefreq`, `priority` and `alternates` (each with `location` and `lang_code`, written as `<xhtml:link rel="alternate" hreflang=...>`). An `items` function that takes one argument is given the request.

Translated pages: `i18n = true` lists each item once per language in `LANGUAGES` (or `languages = ["en", "es"]`, or `get_languages_for_item = item -> codes` for an item's own; the default is `Juango.sitemap_languages(sitemap)`), with `location` called in that language, so `get_absolute_url` reversing an `i18n_patterns` URL gives `/en/...`, `/pt/...`. `alternates = true` adds an `<xhtml:link rel="alternate" hreflang>` for each language, and `x_default = true` one for `x-default` (the `LANGUAGE_CODE` URL without its prefix). `Sitemap(posts; i18n = true)` copies a sitemap with options changed.

Your own templates: `sitemap_urls(sitemaps; template_name = "sitemap.xml", index_template_name = "sitemap_index.xml", content_type = "text/xml")`, or the views `Juango.sitemap_view(sitemaps; template_name, content_type)` and `Juango.sitemap_index_view(sitemaps; template_name, content_type, sitemap_url_name)`. The urlset template gets `urlset` (each with `location`, `lastmod`, `changefreq`, `priority`, `alternates` and `item`), the index template `sitemaps` (each with `location` and `last_mod`), as Django's; `sitemap_url_name` names the URL the index reverses with `section` for each section.

### Syndication feeds

A `Feed` is a view that produces RSS 2.0 or Atom 1.0:

```julia
latest = Feed(title = "My blog", link = "/blog/", description = "The latest posts",
              items = () -> filter(Post; published = true)[1:10],
              item_description = :body, item_pubdate = :created, item_author_name = p -> p.author.username)
by_author = Feed(get_object = (req; id) -> get_object_or_404(objects(User); id),
                 title = u -> "Posts by $(u.username)", link = u -> "/authors/$(u.id)/",
                 items = u -> filter(Post; author = u, published = true))
urlpatterns = [path("feed/", latest), path("feed/atom/", Feed(latest; feed_type = :atom)),
               path("authors/<int:id>/feed/", by_author), ...]
```

Feed-level options (`title`, `link`, `description`, `subtitle`, `items`, `language`, `author_name`, `author_email`, `author_link`, `categories`, `feed_copyright`, `ttl`, `feed_url`) are values or functions of the object that `get_object` returns. Item options are values, functions of the item, or field names:

- `item_title` (default: the item as a string, HTML-escaped, so it is double-escaped in the XML, as Django's)
- `item_description`
- `item_link` (default: `get_absolute_url`)
- `item_pubdate` and `item_updateddate`
- `item_author_name`, `item_author_email` (RSS shows `email (name)`), `item_author_link` (Atom's `uri`)
- `item_guid` (default: the link) and `item_guid_is_permalink` (a guid other than the link is marked `isPermaLink="false"` unless you say otherwise)
- `item_categories`, `item_comments`, `item_copyright`
- `item_enclosures`: `Enclosure(url, length, mime_type)`s or tuples; RSS allows one per item. Or `item_enclosure_url`, `item_enclosure_length` and `item_enclosure_mime_type` for one
- `item_extra_kwargs`: a function of the item giving more values for the item (`Dict("duration" => ...)`), for a custom generator

`feed_guid` is the Atom feed's `<id>` (default: the link). `language` defaults to the active language. `stylesheets` (Django 5.2) puts `<?xml-stylesheet?>`s at the top of an RSS feed: URLs or `Stylesheet(url; mimetype, media)`s (the type is guessed from the URL, `text/xsl` for `.xsl`; `nothing` leaves it out). `feed_extra_kwargs` gives more values for the feed. `feed_type` is `:rss` (RSS 2.0), `:atom`, `:rss091` (RSS 0.91) or a generator type of your own.

The generators are Django's `django.utils.feedgenerator`, usable on their own: `Rss201rev2Feed` (alias `DefaultFeed`), `RssUserland091Feed` and `Atom1Feed`, under the abstract `SyndicationFeed` and `RssFeed`.

```julia
feed = Rss201rev2Feed("Tidbits", "http://example.com/", "A group blog"; language = "en", stylesheets = ["/feed.xsl"])
Juango.add_item!(feed, "Hello", "http://example.com/hello/", "Testing."; pubdate = now(), enclosures = [Enclosure(url, 1234, "audio/mpeg")])
xml = write_string(feed)          # or write(io, feed); Juango.feed_content_type(feed)
```

A custom generator (a podcast feed, say) is a struct with `feed` and `items` fields under one of them, with methods of the hooks `Juango.root_attributes(f)`, `Juango.add_root_elements(f, handler)`, `Juango.item_attributes(f, item)` and `Juango.add_item_elements(f, handler, item)`; `invoke` on the parent type is Python's `super()`, and the handler has `Juango.add_quick_element(handler, name, contents = nothing, attrs = Dict())`, `start_element`, `end_element` and `characters`. Items and the feed are dictionaries with Django's keys (`item["title"]`, `item["pubdate"]`, ... and the extra keywords):

```julia
struct ITunesFeed <: Rss201rev2Feed
    feed::Dict{String,Any}
    items::Vector{Dict{String,Any}}
end
Juango.root_attributes(f::ITunesFeed) =
    merge(invoke(Juango.root_attributes, Tuple{Rss201rev2Feed}, f), Dict("xmlns:itunes" => "http://www.itunes.com/dtds/podcast-1.0.dtd"))
function Juango.add_item_elements(f::ITunesFeed, h, item)
    invoke(Juango.add_item_elements, Tuple{Rss201rev2Feed,Any,Any}, f, h, item)
    Juango.add_quick_element(h, "itunes:duration", item["duration"])
end
podcast = Feed(...; feed_type = ITunesFeed, item_extra_kwargs = ep -> Dict("duration" => ep.duration))
```

`Juango.get_feed(feed, obj, req)` gives the filled generator, as Django's `get_feed`. Attributes are written sorted, as Django's, and control characters raise `Juango.UnserializableContentError`.

`title_template` and `description_template` render each item with `obj` and `site` in the context (`get_context_data = (; item, site, obj, request) -> Dict(...)` gives a context of your own; `Juango.feed_context_data(; kw...)` is the default); a template that doesn't exist falls back to `item_title`/`item_description`, as Django's. Links are made absolute with the request's host, as Django's `add_domain` does (https for a secure request; URLs with a scheme, such as `mailto:`, stay as they are). Naive datetimes are taken to be in `TIME_ZONE`, and dates are written with their offset (`+0100`). The response's `Last-Modified` is the latest item date (with `item_pubdate` or `item_updateddate`). As in Django, an item's author email and link are only written with an author name. An item without `item_link` needs `get_absolute_url`, or the feed raises `ImproperlyConfigured`.

### Flat pages

Simple pages such as "About" or "Terms" can live in the database and be edited in the admin:

```julia
configure!(INSTALLED_APPS = [..., "juango.sites", "juango.flatpages"],   # registers FlatPage in the admin
           MIDDLEWARE = vcat(settings.MIDDLEWARE, [Juango.FlatpageFallbackMiddleware]))
# and/or serve them under a prefix:
urlpatterns = [..., path("pages/", Juango.flatpage_urls())]                 # /pages/about/ shows the page with url "/about/"
```

The fallback middleware turns any 404 into the flat page at that URL, if there is one. It also adds a missing trailing slash, as APPEND_SLASH does. A page renders its `template_name` (default `flatpages/default.html`) with `flatpage` in the context. The page's title and content are HTML from the admin and are inserted unescaped. Pages with `registration_required` send anonymous visitors to the login page. For menus, `{% load flatpages %}{% get_flatpages '/about/' for user as pages %}` lists pages, optionally under a URL prefix. Pages that need a login are included only for a logged-in `user`. A page's URL must start with a slash, end with one when APPEND_SLASH and CommonMiddleware are on, and use only letters, digits and `. _ - / ~` (checked by `full_clean` and the admin, as Django's form). `get_absolute_url(page)` gives the URL where `flatpage_urls()` serves it. `flatpage_sitemap()` is Django's `FlatPageSitemap`. As in Django, flat pages need `juango.sites`: each page belongs to `sites` (`add!(page.sites, site)`), and the view, the middleware, `{% get_flatpages %}` and the sitemap only see the current site's pages (`SITE_ID`, or the request's host when SITE_ID is `nothing`). The admin refuses a URL another page already has on one of the chosen sites. Pages that existed before this change were attached to the SITE_ID site by the flatpages migration `0002_flatpage_sites`.

### Sites and redirects

Add `"juango.sites"` to `INSTALLED_APPS` for a `Site` per domain: `get_current_site(req)` returns the one with `SITE_ID` (default 1; `migrate` creates `example.com`), or with `SITE_ID = nothing` the one matching the request's host. Without the app it returns a `RequestSite` for the host. Sitemaps, feeds and password-reset emails use the site's domain.

`"juango.redirects"` (it needs sites) keeps old URLs in the database and in the admin. Add `RedirectFallbackMiddleware` last in `MIDDLEWARE`: a 404 for a redirected path becomes a 301 to its new path, or 410 Gone when the new path is empty.

### Middleware

A middleware has Django's shape: a factory `get_response -> (req -> response)`.

```julia
function Timing(get_response)
    req -> (t = time(); r = get_response(req); setheader!(r, "X-Time", string(time() - t)); r)
end
configure!(MIDDLEWARE = [Juango.default_settings()[:MIDDLEWARE]..., Timing])
```

A factory can `throw(Juango.MiddlewareNotUsed())` to leave itself out (when a setting turns it off, say); one that returns `nothing` is an `ImproperlyConfigured` error, as in Django. A view that returns `nothing` is an error naming the view.

The defaults are security headers, sessions, `APPEND_SLASH`, CSRF, authentication and htmx (`Vary: HX-Request` and out-of-band messages). As in Django, `APPEND_SLASH` redirects `/foo` to `/foo/` when the response is a 404 (and only `/foo/` resolves), so a middleware after it that answers the 404 first (a redirect from the old URL, a flat page) wins. The common middleware also does Django's `PREPEND_WWW` and `DISALLOWED_USER_AGENTS` (regexes refused with 403), and gives buffered responses a `Content-Length`. Also available:

- `GZipMiddleware` compresses responses of 200 bytes or more for clients that accept gzip, with random padding in the gzip header against BREACH (as Django does). Put it first. Streaming responses are compressed chunk by chunk, each chunk flushed so it still goes out at once.
- `BrokenLinkEmailsMiddleware` emails `MANAGERS` (via `mail_managers`) when a page linked from somewhere returns 404, unless `DEBUG` is on. Links from your own site are reported as broken internal links. Like Django it ignores requests without a referer, search engines, and paths matching `IGNORABLE_404_URLS` regexes.
- `ConditionalGetMiddleware` gives GET responses an `ETag` and answers `If-None-Match`/`If-Modified-Since` with 304 Not Modified.

#### Security settings

`SecurityMiddleware` (in the defaults) handles HTTPS and security headers:

```julia
configure!(SECURE_SSL_REDIRECT = true,                         # http:// -> https:// (SECURE_SSL_HOST, SECURE_REDIRECT_EXEMPT)
           SECURE_HSTS_SECONDS = 31536000, SECURE_HSTS_INCLUDE_SUBDOMAINS = true, SECURE_HSTS_PRELOAD = false,
           SECURE_PROXY_SSL_HEADER = ("X-Forwarded-Proto", "https"))   # behind a proxy that sets this header
```

It also sends `X-Content-Type-Options: nosniff`, `X-Frame-Options` (`X_FRAME_OPTIONS`, default `DENY`), `Referrer-Policy` (`SECURE_REFERRER_POLICY`) and `Cross-Origin-Opener-Policy` (`SECURE_CROSS_ORIGIN_OPENER_POLICY`). `is_secure(req)` is true for requests served over TLS, or when `SECURE_PROXY_SSL_HEADER` names a header the proxy sets. Set that only if the proxy always sets or strips the header. Likewise `USE_X_FORWARDED_HOST = true` makes `get_host(req)` (and ALLOWED_HOSTS) use the proxy's `X-Forwarded-Host`, and `USE_X_FORWARDED_PORT = true` makes `get_port(req)` use `X-Forwarded-Port`.

For an API or assets used by pages on other origins (a separate front end, `localhost:3000` while developing), add `CorsMiddleware` (django-cors-headers) as early in `MIDDLEWARE` as it can go, before `CommonMiddleware`:

```julia
configure!(MIDDLEWARE = vcat([CorsMiddleware], settings.MIDDLEWARE),
           CORS_ALLOWED_ORIGINS = ["https://app.example.com", "http://localhost:3000"],
           CORS_URLS_REGEX = r"^/api/")              # only these URLs (default: all)
```

- **Preflights:** the middleware answers them itself, a browser's `OPTIONS` with `Access-Control-Request-Method`. They get `CORS_ALLOW_METHODS`, `CORS_ALLOW_HEADERS` and `CORS_PREFLIGHT_MAX_AGE` (a day).
- **Other responses:** an allowed origin gets `Access-Control-Allow-Origin`. Responses for the matched URLs vary on `Origin`.
- **Which origins:** `CORS_ALLOWED_ORIGIN_REGEXES` matches origins by pattern, and `CORS_ALLOW_ALL_ORIGINS` allows any (sending `*` unless `CORS_ALLOW_CREDENTIALS`).
- **Cookies and headers:** `CORS_ALLOW_CREDENTIALS` lets the page send cookies. `CORS_EXPOSE_HEADERS` lists response headers its JavaScript may read.
- **Origins from the database:** a `check_request_enabled` receiver (sender `:cors`) returning true allows an origin.
- **Also:** `CORS_ALLOW_PRIVATE_NETWORK` answers Chrome's private network preflights, and `manage.jl check` reports misconfigured settings (`corsheaders.E001`-`E015`).

For a Content-Security-Policy, add `ContentSecurityPolicyMiddleware`:

```julia
configure!(SECURE_CSP = Dict("default-src" => [CSP.SELF], "script-src" => [CSP.SELF, CSP.NONCE],
                             "upgrade-insecure-requests" => true),
           SECURE_CSP_REPORT_ONLY = Dict("img-src" => [CSP.SELF, "data:"]))
```

```html
<script nonce="{{ csp_nonce }}">...</script>
<script {% csp_nonce_attr %}>...</script>      <!-- nonce="..." only when there is a nonce, as Django's tag -->
{% csp_nonce_attr form.media %}                <!-- a form's media, each tag with the nonce -->
```

`CSP.NONCE` becomes the request's nonce, if a template used `csp_nonce`. `<script {% csp_nonce_attr %}>` writes `nonce="..."` (nothing
without a nonce), and `{% csp_nonce_attr form.media %}` a form's `<link>` and `<script>` tags with the nonce on each, as Django 6's. `csp_override(view, policy)` changes the policy for one view (`nothing` sends none). `manage.jl check --deploy` lists settings that are unsafe in production.

#### HTTP caching decorators

```julia
never_cache(view)                                   # Cache-Control: max-age=0, no-cache, no-store, must-revalidate, private
cache_control(view; max_age = 3600, public = true)  # any directives; Juango.patch_cache_control!(resp; ...) for a response
vary_on_headers(view, "Accept-Language")            # vary_on_cookie(view)
etag(view, (req; id) -> string(get(Post; id).updated))
last_modified(view, (req; id) -> get(Post; id).updated)
condition(view; etag_func, last_modified_func)      # both
```

`etag`, `last_modified` and `condition` answer conditional requests without running the view: 304 for an unchanged GET or HEAD, 412 when an `If-Match` or `If-Unmodified-Since` precondition fails.

Django's `utils.cache` helpers are there for responses: `Juango.patch_cache_control!` (directives keep their order; `no_cache = "Set-Cookie"` names fields), `Juango.patch_vary_headers!(resp, ["Cookie"])` (names compared in any case; `*` stands for all), `Juango.has_vary_header`, `Juango.get_max_age`, `Juango.patch_response_headers!(resp; cache_timeout)` and `Juango.add_never_cache_headers!`.

### Admin

```julia
Admin.register!(Post; list_display=[:title, :author, :published, "Words" => p -> length(split(p.body))],
                search_fields=[:title, :body], list_filter=[:published, :author])
```

The admin gives you login, a model index, change lists (search, filters, pagination), add/change forms with validation, and delete confirmation that shows cascade effects. Users and groups are registered automatically, with password hashing in the user form.

URLs are Django's: each model is under its app (`/admin/blog/post/`, `/admin/blog/post/3/change/`, `/admin/auth/user/`), so models with the same name in different apps don't collide. The index groups models by app, and `/admin/blog/` lists one app's. Pages reverse with Django's names, `{% url 'admin:blog_post_change' post.pk %}`, `admin:blog_post_changelist`, `_add`, `_delete`, `_history` and `admin:app_list` (`app = "blog"`), or with the generic `admin:changelist` / `admin:change` given `app`, `model` and `id`. More options:

```julia
function publish(admin, req, qs)                    # an action: runs on the selected objects
    update!(qs; published = true)
    message!(req, :success, "Published $(count(qs)).")
end

Admin.register!(Post;
    list_display = [:title, :author, :published],
    list_editable = [:published],                   # edit right in the change list
    date_hierarchy = :created,                      # drill down by year / month / day
    actions = [Admin.action(publish; description = "Publish selected", confirm = true), Admin.export_csv],
    fieldsets = ["Content" => [:title, :slug, :body], "Publishing" => [:author, :published]],
    readonly_fields = [:views],
    prepopulated_fields = Dict(:slug => [:title]),  # filled while typing, when adding
    autocomplete_fields = [:author],                # search box (Author's admin needs search_fields)
    raw_id_fields = [],                             # or a plain id box for huge tables
    inlines = [Admin.TabularInline(Comment; fields = [:name, :body], extra = 1)],   # or StackedInline
    save_as = true)                                 # "Save as new"
```

- **Fieldsets, as Django's.** A fieldset is `"Title" => [:title, (:slug, :status)]` (a tuple is one line: those
  fields side by side) or `"Title" => (fields = [...], classes = ["collapse", "wide"], description = "Shown above
  the fields (HTML)")` (a NamedTuple or a Dict, Django's dict form). A `"collapse"` fieldset folds away in a
  `<details>` unless one of its fields has an error. `fields = [(:first, :last), :email]` puts fields on one line
  without fieldsets (`get_fields` may return lines too), and a `StackedInline` takes the same `fields` and
  `fieldsets`; an inline with `classes = ["collapse"]` folds away too. `ma.fieldsets` holds `Admin.AdminFieldset`s
  (`name`, `lines`, `classes`, `description`).
- **Inlines: "Add another".** Each inline ends with its empty form (`__prefix__`, hidden) and Django's
  `data-inline-formset`; the change form's script (Django's inlines.js, without jQuery) adds an "Add another …" link
  that copies it, gives added rows a "Remove" link, keeps `TOTAL_FORMS`, `max_num` and `min_num` right, and fires
  Django's `formset:added` (on the new row) and `formset:removed` events with `event.detail.formsetName`:
  `document.addEventListener("formset:added", e => ...)` in a `{% block admin_change_form_document_ready %}{{
  block.super }}...` of your own. (An inline with nested inlines has no "Add another": its extra rows are on the page.)
- **Media.** `media = Media(js = ["admin/js/mine.js"], css = Dict("all" => ["admin/css/mine.css"]))` on
  `register!` (Django's `ModelAdmin.Media`) and on an inline; the change form's `{{ media }}` (in its `extrahead`)
  has the admin's, the form's widgets', and each inline's with its widgets'; the change list's has the admin's and
  the `list_editable` widgets'.
- **Bulk delete** is a built-in action with a confirmation page; `delete_action = false` removes it.
- **Actions, as Django's.** The change list's action bar shows "0 of 25 selected"; when every row of the page is
  checked, "Select all 120 posts" runs the action on the whole list as searched and filtered (`select_across`), not
  only on this page. `actions_on_top = true`, `actions_on_bottom = false` and `actions_selection_counter = true` place
  the bar and its counter; `actions = nothing` takes every action away. `Admin.action(f; description,
  description_plural, permissions = [:change], location)`: the change list shows `description_plural` (both may hold
  `%(verbose_name_plural)s`), `permissions` offers it only to users with one of them (`:publish` asks the admin's
  `has_publish_permission = req -> Bool`, else the model permission `app.publish_post`), and `location =
  Admin.ActionLocation.CHANGE_FORM` (or both locations in a list) puts it on each object's change page too, run on
  that object (Django 6.1's change form actions; `admin/change_form_actions.html`). Site-wide actions:
  `Admin.add_action!(export_selected)` gives every model of `Admin.site` the action (`add_action!(site, f; name)` for
  another site), `Admin.disable_action!("delete_selected")` takes one away (a ModelAdmin that names it in `actions`
  keeps it), `Admin.get_action(site, name)`. `get_actions = (req, actions, location) -> actions` narrows them per
  request. The bar is `admin/actions.html`, looked up per app and model as the pages are.
- **Change history.** Every add, change and delete is recorded as a `LogEntry`. Its `change_message` is JSON, as
  Django's (`[{"changed": {"fields": ["Title"]}}, {"added": {"name": "comment", "object": "Nice"}}]`, made by
  `Admin.construct_change_message(form, inlines, add)`), and `Juango.get_change_message(entry)` (`{{
  entry.get_change_message }}`) gives it as text in the active language: "Changed Title. Added comment “Nice”."
  (Old text messages are shown as they are.) `get_edited_object(entry)` and `get_admin_url(entry)` (the change page,
  or `nothing`) as Django's. Each object has a history page, 100 entries a page (`?p=2`), and the index lists your
  recent actions. Record your own entries with `log_action!(user, obj, CHANGE, "Published.")` (text) or a change
  message list. As in Django, a proxy model's objects are logged under the proxy's own content type, so a
  proxy's admin and its concrete model's admin each show their own history.
- **Links and URL filters.** The login page links to the password reset ("Forgotten your login credentials?") when
  the project has a URL named `admin_password_reset` (`path("admin/password_reset/", PasswordResetView(); name =
  "admin_password_reset")`), and the header to the documentation when `admindocs_urls()` is mounted. `{% load
  admin_urls %}` gives Django's `admin_urlname` and `admin_urlquote` filters: `{% url opts|admin_urlname:'change'
  object.pk|admin_urlquote %}`.
- **Permissions apply** to actions (their `permissions`; an action without them is offered to everyone who sees the
  page, as Django's) and to inlines (add, change and delete on the inline model).

**Filters, permissions per object, and request-dependent options:**

```julia
decade = Admin.ListFilter("decade born", "decade";                     # Django's SimpleListFilter
    lookups = (req, admin) -> ["80s" => "in the eighties", "90s" => "in the nineties"],
    queryset = (req, qs, v) -> filter(qs; born__year__range = v == "80s" ? (1980, 1989) : (1990, 1999)))

Admin.register!(Person;
    list_filter = [decade, :is_active, :email => :empty, :team => :related_only],
    has_change_permission = (req, obj) -> obj === nothing || obj.owner_id == req.user.id,   # also view, add, delete
    queryset = req -> filter(objects(Person); company = req.user.company),
    get_list_display = req -> req.user.is_superuser ? [:name, :salary] : [:name],          # get_list_filter, get_search_fields,
    get_readonly_fields = (req, obj) -> obj === nothing ? [] : [:email],                   # get_ordering, get_fields too
    list_select_related = [:team], show_full_result_count = false,
    urls = [path("<str:id>/promote/", promote; name = "person_promote")])                 # admin/hr/person/3/promote/
```

The filters are Django's, with its URL parameters, so its links and bookmarks work: a boolean
(`is_active__exact=1`, "Unknown" when nullable), choices (`status__exact=p`), a date (Today, Past 7
days, This month, This year: `born__gte` / `born__lt`), a foreign key, many-to-many or reverse
relation (`team__id__exact=3`, `team__isnull=True`, in the related admin's ordering; `:team =>
:related_only` lists only those in use), a field through a relation (`:team__city`), or any other
field (its values in use). Other parameters are lookups, as in Django: `?name__startswith=A` on the
model's own fields, or through a relation a list filter names; others get a 400, and a value that
doesn't fit (`?born__gte=soon`) sends back to the unfiltered list (`?e=1`). A parameter given more than once
filters by any of its values (`?team__id__exact=3&team__id__exact=4`), and `f__in=a,b` by a list.

A field can name its filter, as Django's `("is_staff", BooleanFieldListFilter)`: `:team => Admin.AllValuesFieldListFilter`
(or `BooleanFieldListFilter`, `ChoicesFieldListFilter`, `DateFieldListFilter`, `RelatedFieldListFilter`,
`RelatedOnlyFieldListFilter`, `EmptyFieldListFilter`), or a filter of its own, Django's `FieldListFilter` subclass:

```julia
list_filter = [:name => Admin.FieldListFilter(expected_parameters = path -> [path * "__in"], list_separator = "|"),
               :is_active => Admin.FieldListFilter(base = Admin.BooleanFieldListFilter, template = "admin/my_filter.html"),
               :born => Admin.FieldListFilter(expected_parameters = p -> [p * "__decade"], title = "decade",
                   choices = (req, admin, p) -> ["1990s" => Dict(p * "__decade" => "199")],
                   queryset = (req, qs, values) -> ..., has_output = (req, admin) -> true)]
```

As Django's, a filter shows only when it has something to offer (`has_output`: a relation with a single choice, a
`ListFilter` whose `lookups` return nothing), and one not shown doesn't filter. Each filter's sidebar section is
`admin/filter.html` (given `title`, `choices` with `display`, `query_string` and `selected`, and `spec`), or the
`template` of its `ListFilter` or `FieldListFilter`.

The search splits the term into words (a quoted phrase is one) and each must match one of
`search_fields`: a field is searched with `icontains`, `"^name"` with `istartswith`, `"=name"` with
`iexact`, `"@name"` with full-text `search`, and `"age__exact"` or `"team__name__startswith"` with
that lookup (an exact lookup on a number skips words that aren't numbers). Searching or filtering
across a many-to-many or reverse relation lists each row once.

- **Big tables.** A foreign key to a table with more than `ADMIN_FK_SELECT_LIMIT` rows (1000) becomes a search box when the related model is in the admin with `search_fields`, else an id box, instead of a select of every row (`raw_id_fields` and `autocomplete_fields` choose explicitly; `ADMIN_FK_SELECT_LIMIT = nothing` turns this off).
- **Autocomplete.** An `autocomplete_fields` select (a foreign key or a many-to-many field) is searched through the admin's `autocomplete/` endpoint (`admin:autocomplete`), as Django's AutocompleteJsonView: `?app_label=&model_name=&field_name=` name the relation being filled and `term` the search, which the related model's admin answers with its `get_search_results` (else its `search_fields`, `^`/`=`/`@` included), narrowed by the field's `limit_choices_to`, 20 to a `page`: `{"results": [{"id", "text"}], "pagination": {"more"}}`, the ids being the field's `to_field` values. The user needs view or change permission on the related model. A many-to-many select keeps what's chosen while searching again.
- **Filters.** `:field => :empty` filters on empty values and `:fk => :related_only` lists only the related objects in use.
- **Permissions per object.** `has_*_permission(req, obj)` is asked for the model (with `obj = nothing`) and for each object, so a change page can be view-only for some objects. Custom views in `urls` run behind the admin's login and permission checks.
- **Hooks**, as Django's ModelAdmin methods:
  - `save_model = (req, obj, form, change) -> ...`: stamp `obj.created_by = req.user`, then `save!(obj)`.
  - `save_related`, `delete_model`, `delete_queryset`: the rest of saving, and deleting.
  - `response_add`/`response_change`/`response_delete`: where to go afterwards.
  - `get_form`: build the change form yourself.
  - `formfield_for_foreignkey`/`_manytomany`/`_choice_field = (req, field) -> field`: narrow a select per request, for example `ModelChoiceField(filter(Team; org = req.user.org))`.
  - `formfield_overrides = Dict(:text => Dict(:widget => ...))` and `radio_fields = [:status]`.
- **Change list:**
  - Clicking a column header sorts by it (`?o=2.-1`). Columns of model fields sort, and `Admin.display(f; description, boolean, ordering, empty_value)` columns sort when given an `ordering`.
  - `list_display_links`, `sortable_by`, `empty_value_display` and `search_help_text`.
  - `save_on_top = true` repeats the save buttons above the form.
- **Your own password.** The user tools link to `admin:password_change` (`/admin/password_change/`), where staff change their own password in the admin's look, then `admin:password_change_done`. A site's `password_change_template` and `password_change_done_template` replace the pages. The user admin's page for setting someone else's password is `admin:user_password_change`.

**Templates.** The admin's pages extend `admin/base_site.html`, which extends `admin/base.html`, so a
project's `templates/admin/base_site.html` changes every page, as in Django: `{% extends "admin/base.html" %}`
(or `"admin/base_site.html"`, the admin's own) with Django's blocks: `title`, `branding`, `extrastyle`,
`extrahead`, `bodyclass`, `header`, `usertools`, `welcome-msg`, `userlinks`, `nav-global`, `breadcrumbs`,
`messages`, `pretitle`, `content_title`, `content_subtitle`, `object-tools`, `content`, `sidebar`, `footer`
and `extrabody`. The change form adds `form_top`, `field_sets`, `after_field_sets`, `inline_field_sets`,
`after_related_objects`, `submit_buttons_top`/`_bottom` and `admin_change_form_document_ready`; the change list
`search`, `date_hierarchy`, `result_list`, `pagination` and `filters`. A model's pages look for
`admin/<app>/<model>/<page>.html`, then `admin/<app>/<page>.html`, then the admin's (`change_form.html`,
`change_list.html`, `delete_confirmation.html`, `delete_selected_confirmation.html`, `object_history.html`,
`popup_response.html`, and the included `submit_line.html` (block `submit-row`), `change_form_object_tools.html`
and `change_list_object_tools.html` (block `object-tools-items`)), so one model's change form is
`templates/admin/blog/post/change_form.html` with `{% extends "admin/change_form.html" %}`. `register!`'s
`change_form_template`, `add_form_template`, `change_list_template`, `delete_confirmation_template`,
`delete_selected_confirmation_template`, `object_history_template` and `popup_response_template` name others,
and an inline's `template` replaces `admin/inline_group.html`.

**Overriding views and more hooks.** As overriding a Django ModelAdmin's views, `changelist_view`, `add_view`,
`change_view`, `delete_view` and `history_view` replace a page, and may call the admin's with `extra_context` for
its template (a change form's `"show_save"`, `"show_save_and_continue"`, `"show_save_and_add_another"` and
`"show_delete" => false` hide those buttons):

```julia
Admin.register!(Article;
    changelist_view = (req, ma) -> Admin.changelist_view(req, ma; extra_context = Dict("extra_var" => "Hello!")),
    change_view = (req, ma, id) -> Admin.change_view(req, ma, id; extra_context = Dict("show_delete" => false)),
    form = (; kw...) -> ModelForm(Article; kw..., clean = check_dates),     # the change form (Django's ModelAdmin.form)
    radio_fields = Dict(:status => Admin.HORIZONTAL),                      # or Admin.VERTICAL
    get_changeform_initial_data = req -> Dict(:title => "Untitled"),
    has_module_permission = req -> req.user.is_superuser)                  # listed on the index and sidebar or not
```

Also `paginator = (qs, per_page) -> ...` / `get_paginator = (req, qs, per_page) -> ...`, `get_list_display_links =
(req, list_display) -> ...`, `get_sortable_by`, `get_list_select_related`, `get_autocomplete_fields = req -> ...`,
`get_inline_instances = (req, obj) -> inlines` (none on the add page, say), `get_changelist_form = req -> row_form`
and `get_changelist_formset = req -> formset_factory` (the `list_editable` rows). A site has Django's `site_url`
(the "View site" link; `nothing` hides it), `enable_nav_sidebar` (a sidebar of the apps and models on every page
but the index; on by default), `empty_value_display`, `final_catch_all_view` (any other URL under the site sends a
visitor to the login page and is a 404 for staff, after adding a missing slash; on by default, so mount
`admindocs_urls()` and other `admin/...` URLs before the admin's), `password_change_form`, and the hooks
`each_context = req -> Dict(...)` (variables for every page; `Admin.each_context(req)` is the whole set),
`get_app_list = (req, app_label) -> apps` (`Admin.get_app_list`, Django's structure: `name`, `app_url`,
`models` with `perms`, `admin_url`, `add_url` ...; apps by name and each app's models by name, as Django's) and
`get_log_entries = req -> queryset` (the index's recent actions): `Admin.AdminSite("staff"; site_url = nothing)` or
`Admin.site.site_url = "/home/"`. As overriding Django's AdminSite views, `index_view = req -> ...`,
`app_index_view = (req, app_label) -> ...`, `login_view`, `logout_view`, `password_change_view` and
`password_change_done_view` replace a site's pages, and may call `Admin.index(req; extra_context)`,
`Admin.app_index(req; app, extra_context)`, `Admin.admin_login`, `Admin.admin_logout`, `Admin.admin_password_change`
and `Admin.admin_password_change_done` (each taking `extra_context`).

A ModelAdmin's `get_formsets_with_inlines = (req, obj) -> [(formset_class, inline), ...]` (the default is
`Admin.get_formsets_with_inlines(ma, req, obj)`) and `get_formset_kwargs = (req, obj, inline, prefix) -> Dict`
(`Admin.get_formset_kwargs`; `:form_kwargs => Dict(:initial => ...)` gives the rows initial values) are Django's.
`get_urls = ma -> urls` gives a model's own URL patterns in place of its default ones (`Admin.get_urls(ma)`, named as
Django's `<app>_<model>_changelist`, `_add`, `_change`, `_delete`, `_history`); a page it gives another URL is linked
there by the admin too:

```julia
Admin.register!(Action; get_urls = ma -> vcat(Any[path("!add/", req -> Admin.add_view(req, ma); name = "blog_action_add")],
                                              filter(p -> p.name != "blog_action_add", Admin.get_urls(ma))))
```

**More than one admin site:**

```julia
staff = Admin.AdminSite("staff"; site_header = "Staff area", has_permission = req -> req.user.is_staff,
                        urls = [path("stats/", stats; name = "stats")])
Admin.register!(Order; site = staff)
urlpatterns = [path("admin/", Admin.urls()), path("staff/", Admin.urls(staff))]
```

Each site has its own registry, titles, permission check and URL namespace (`"staff:index"`). Its pages use the same templates. While a site handles a request, `admin:` URL names resolve to that site, so `{% url 'admin:changelist' ... %}` in a template points at the right one (Django's `current_app`).

### Admin documentation

Add `"juango.admindocs"` to `INSTALLED_APPS` and `path("admin/doc/", admindocs_urls())` before the admin's URLs. Staff then get pages listing the models (fields, relations, docstrings, and their methods: the functions of the model's module whose first argument is the model, those taking nothing else and computed attributes among the fields, the others under "Methods with arguments"), the URL patterns with their views' docstrings, and the template tags and filters. Docstrings are rendered as Markdown (Django renders reStructuredText), with Django's roles as links: :model:`app.model`, :view:`Main.article_detail`, :template:`blog/post.html`, :filter:`date` and :tag:`url`.

### Testing

```julia
using Juango.Testing

c = Client()
r = get(c, "/posts/hello/")
@test r.status == 200 && r.context["post"].title == "Hello" && r.templates == ["post.html"]
force_login!(c, user)
r = post(c, "/posts/new/", Dict("title" => "X", ...); follow=true)
```

The client keeps cookies, skips CSRF unless you pass `Client(enforce_csrf=true)`, and never opens a socket. It works as Django's:

- **Requests.** `request(c, "PUT", path; ...)` sends any method. `query_params = Dict(...)` adds a query string for any method. `data` sent with a JSON `content_type` is encoded as JSON, and a string `data` is sent as the body.
- **Following redirects.** `follow = true` follows redirects with GET, except a 307 or 308, which keeps the method and data. Relative and absolute URLs are followed, and `redirect_chain(r)` lists the steps. A loop, or more than 20 redirects, throws `RedirectCycleError`.
- **Sessions and logins.** `c.session` is the client's session; change it and call `save_session!`. `login!(c; username, password)` and `force_login!(c, user)` log a user in. `logout!(c)` logs them out of the session (emptying it, as `user_logged_out` reports) and forgets the cookies.
- **Errors.** `Client(raise_request_exception = true)` throws an error from a view in the test, instead of returning the 500 page (Django's default).

**A throwaway test database.** `julia --project manage.jl test [--keepdb] [--failfast] [--debug-mode] [--buffer] [--debug-sql] [--pdb] [--durations[=N]] [--timing] [--tag=T] [--exclude-tag=T] [--parallel[=N]] [--reverse] [--shuffle[=SEED]] [-k PATTERN] [file ...]` runs each test file with `DEBUG = false` whatever the settings say, as Django's runner does (`--debug-mode` keeps it; settings computed from DEBUG in settings.jl, such as a debug-only middleware list, stay as they were), and with mail collected in `outbox` whatever `EMAIL_BACKEND` is. As Django's runner, `--buffer` shows a file's output only if it fails, `--debug-sql` prints the SQL a failing file ran, `--pdb` opens a Julia REPL at each failing file (with `err`, `bt` and `file` set, and the test database still there to query; Ctrl-D goes on; not with `--parallel`), `--durations=N` lists the N slowest files (10 by default, 0 for all), `--timing` reports the test database's setup and teardown time, and `--tag=slow` / `--exclude-tag=slow` pick files by a `# tags: slow, integration` line near their top (comma-separated tags pick any of them). `--parallel=N` deals the test files among N processes run at once (`--parallel` alone: one per CPU thread), each with its own test database (`test_<name>_1`, `test_<name>_2`, ...); a worker's output is printed when it finishes. A project with a single `test/runtests.jl` has one file, so it runs in one process. Without file arguments it runs `test/runtests.jl`, or else `tests/test*.jl` followed by each installed app's `tests.jl` and `tests/test*.jl` (Django's discovery). `manage.jl test accounts` runs one app's tests. It carries on after a failing file unless `--failfast` (`-k` picks files by name; `--shuffle` prints its seed so an order that fails can be repeated). It runs the tests against a database of their own, so they never touch the development one: SQLite in memory, or `test_<name>` on the same PostgreSQL or MySQL server (created, migrated, and dropped afterwards; `--keepdb` reuses it). `TEST_DATABASE` names another. A suite run with `julia test/runtests.jl` or `Pkg.test()` does the same with:

```julia
db = Juango.Testing.setup_test_database()          # (keepdb = true to reuse it)
try
    include("test_models.jl")
finally
    Juango.Testing.teardown_test_database(db)
end
```

Every database in `DATABASES` gets its test copy, created and migrated in turn ("default" first), and an alias with the same database as another shares its copy. A Dict database setting takes Django's `"TEST"` options:

- `"NAME"`: the test database's name, instead of `test_<name>` (for SQLite a file, made afresh and deleted afterwards, instead of memory). It is refused if it names one of the real databases, or one the server keeps for itself (`postgres`, `template1`, `mysql`, ...): it would be dropped.
- `"MIGRATE" => false`: the tables are made from the models instead of by running the migrations (pre_migrate and post_migrate are still sent).
- `"TEMPLATE"` (PostgreSQL), `"CHARSET"` (PostgreSQL's encoding, MySQL's character set; utf8mb4 by default) and `"COLLATION"` (MySQL; PostgreSQL refuses it, as Django's): how the test database is created.
- `"MIRROR" => "default"`: no test database of its own: the alias is redirected to the other's (a replica that would see the primary's writes, as Django's test mirrors). It shares the other alias's connections, so on SQLite it even sees the same transaction.
- `"DEPENDENCIES" => ["other"]`: create this database after those (an alias depends on "default" unless it says otherwise); a circular dependency is `ImproperlyConfigured`.

```julia
configure!(DATABASES = Dict(
    "default" => Dict("URL" => "postgresql://db1/shop", "TEST" => Dict("NAME" => "shop_tests", "TEMPLATE" => "template0")),
    "replica" => Dict("URL" => "postgresql://db2/shop", "TEST" => Dict("MIRROR" => "default"))))
```

For data that a group of tests shares and none may keep (Django's `setUpTestData`), create it inside an outer `rollback_after` and give each test its own inner `rollback_after`: they nest as savepoints.

For browser automation or any real HTTP client, `with_live_server` runs the app on a free port for the block (Django's `LiveServerTestCase`). It serves static files even with `DEBUG` off, and allows its host for the block. The server answers in other tasks, so on Postgres and MySQL it only sees committed data: create test data outside `rollback_after`.

```julia
with_live_server() do s
    r = HTTP.get(s.url * "/posts/")              # also live_server_url()
end
```

To catch N+1 queries, `count_queries` runs a function and counts the SQL statements it executed:

```julia
r, n = count_queries(() -> get(c, "/posts/"))
@test n <= 3
```

**Helpers** for tests:

```julia
rollback_after() do                                  # undo every change at the end (like Django's TestCase)
    create(Post; title = "draft")
    override_settings(DEBUG = false) do              # settings changed just for this block
        r = get(Client(), "/posts/")
        @test assert_contains(r, "draft")            # also: count=, status=, html=true; assert_not_contains
        @test assert_template_used(r, "posts/list.html")
    end
end
@test assert_redirects(get(Client(), "/secret/"), "/accounts/login/?next=%2Fsecret%2F")
@test assert_num_queries(() -> collect(select_related(objects(Post), :author)), 1)   # a failure lists the queries; db = "other"
qs = capture_queries(() -> get(Client(), "/posts/"))   # Django's CaptureQueriesContext: [(sql, params, time), ...]
@test assert_messages(r, [Juango.Message(:success, "Saved.")])  # the messages the request left (ordered = false too)
@test assert_url_equal("/x/?a=1&b=2", "/x/?b=2&a=1")     # query parameters in any order
@test assert_xml_equal("<a x='1' y='2'/>", "<a y='2' x='1'/>")   # also assert_xml_not_equal
@test assert_form_error(form, :title, "This field is required.")
@test assert_html_equal(html, "<p class='a b'>Hi</p>")   # whitespace, attribute and class order ignored
@test assert_in_html("<li>one</li>", r; count = 2)      # also assert_contains(r, ...; html = true)
@test assert_json_equal(r, Dict("ok" => true))           # a response or a JSON string, key order ignored
@test assert_queryset_equal(order_by(qs, "title"), ["a", "b"]; transform = p -> p.title)   # ordered = false too
@test assert_formset_error(formset, 1, :qty, "Enter a whole number.")   # form 1; nothing: the non-form errors
@test assert_field_output(IntegerField(), Dict("3" => 3), Dict("x" => ["Enter a whole number."]))

req = get(RequestFactory(), "/posts/"; data = Dict("page" => 2))   # call a view directly, no middleware
req.user = user
resp = post_list(req)
```

The `assert_*` functions return `true` or throw an `AssertionError` that says what went wrong (in Django's words, after `msg_prefix = "..."` if you give one), so `@test assert_...` reports it. `assert_template_used(r, name; count = 1)` checks how often a template was rendered; `r.templates` lists the view's template and those it extends and includes, as Django's. `assert_num_queries` and `capture_queries` count the queries of the default database (`db = "other"` for another, `db = nothing` for all) run by the block's task and the tasks it starts with `run_async`, without a transaction's BEGIN and COMMIT, and DEBUG needn't be on. `assert_messages` takes a test client response (or a request: `response_request(r)` is the request a response answered, Django's `response.wsgi_request`) and `Juango.Message`s, compared by level, text and extra tags. `assert_redirects` treats `http://testserver/x/` and `/x/` as the same URL; for a response from `get(c, url; follow = true)` it checks the redirect chain, and with `client = c` it fetches the target. `load_fixtures(names...)` loads fixture files.

Besides `get` and `post`, the client has Django's `put`, `patch`, `delete` and `options` (the body as a string or bytes with `content_type`, or a Dict sent as JSON with `content_type = "application/json"`), `head` and `trace`, and `secure = true` for an HTTPS request.

### Static files

`collectstatic` copies `STATIC_DIRS` and each app's `static/` into `STATIC_ROOT`. Where static files are looked for is `STATICFILES_FINDERS` (default `[FileSystemFinder(), AppDirectoriesFinder()]`); a finder of your own subtypes `Juango.StaticFinder` and defines `find_static(finder, path)` and `list_static(finder)`. `{% get_static_prefix %}` and `{% get_media_prefix %}` give `STATIC_URL` and `MEDIA_URL`. With `STATICFILES_STORAGE = :manifest` it also writes copies with a content hash in the name (`css/site.55e7cbb9ba48.css`) and a `staticfiles.json` manifest. It rewrites `url(...)` and `@import` references inside CSS to the hashed names. Then, with `DEBUG` off, `{% static "css/site.css" %}` gives the hashed URL, so a web server can tell browsers to cache static files forever. A name missing from the manifest raises an error.

`collectstatic` has Django's options (`manage.jl collectstatic --noinput --clear --link --dry-run -i "*.map" --no-default-ignore --no-post-process`, or `collectstatic(; clear, link, dry_run, ignore_patterns, use_default_ignore_patterns, post_process, interactive, verbosity)`): without `--noinput` it asks before overwriting a `STATIC_ROOT` that has files in it (`Type 'yes' to continue`); files whose copy is as new as they are are left alone (`0 static files copied to '/srv/static', 42 unmodified.`); `--clear` deletes what's there first; `--link` makes symbolic links; `--dry-run` changes nothing; `CVS`, `.*` and `*~` are ignored unless `--no-default-ignore`, and `-i PATTERN` ignores more; `--no-post-process` skips the hashed names and `.gz` copies. A `STATIC_DIRS` entry may be `("prefix", dir)`: its files are found and collected under `prefix/`.

The static files can go to any storage, as Django's `STORAGES["staticfiles"]`: `Dict(:BACKEND => :s3, :OPTIONS => Dict(:bucket_name => "assets", :custom_domain => "cdn.example.com"))` (django-storages' S3StaticStorage), `:s3_manifest` (S3ManifestStaticStorage: hashed names on S3), or any `Storage` (with `OPTIONS` `manifest = true` for hashed names). `collectstatic` saves through the storage (the hashed copies are made locally, then uploaded with the manifest), and `{% static %}` gives the storage's URLs. The manifest's options are Django's ManifestFilesMixin's, in `OPTIONS`: `manifest_name` ("staticfiles.json"), `manifest_strict` (`false`: a name missing from the manifest is hashed from the stored file), `keep_intermediate_files` (keep the hashed names of earlier passes), `support_js_module_import_aggregation` (also rewrite JavaScript modules' `import ... from "./x.js"`, `export ... from`, `import "./x.js"` and `import("./x.js")`) and `manifest_storage` (a storage of its own for the manifest).

**Serving them without nginx** (WhiteNoise built in): with `SERVE_STATIC = true` and `DEBUG` off, Juango serves `STATIC_URL` from `STATIC_ROOT` itself. Hashed names are sent with `Cache-Control: public, max-age=31536000, immutable`, others with `max-age=60` (`STATIC_MAX_AGE`) and an ETag, answered with 304 when unchanged. `collectstatic` writes `.gz` copies of text files (CSS, JavaScript, SVG, JSON...; `STATIC_COMPRESS = false` turns that off), sent to clients that accept gzip, with `Vary: Accept-Encoding`. Byte ranges work, files up to 1 MB are kept in memory (`STATIC_MAX_MEMORY_FILE`), and paths can't leave `STATIC_ROOT`. For uploads, see `protected_media`.

### Model introspection

Generic code that works on any model, such as an audit log, an undo, a CSV export or a "copy
this row" helper, can ask a model about its fields. This is Django's `Model._meta` and field
methods:

```julia
for f in concrete_fields(Material)           # columns, multi-table parents' first; no m2m, no automatic id
    f.name, attname(f), column(f), f.kind    # :plate, :plate_id, "plate_id", :fk
    is_relation(f) && related_model(f)       # Plate
    v = value_from_object(f, obj)            # the stored value: a foreign key's id, a Decimal, a datetime...
    x = value_to_json(f, v)                  # what dumpdata writes: "19.90", "2026-11-14T18:21:17.605Z"
    @assert value_from_json(f, x) == v       # and back, ready for update! or setproperty!
end
many_to_many(Material)                       # m2m fields; through(Material, :tags) is the join model
model_label(Material), get_model("lab.Material")
```

The automatic primary key is `obj.pk`, not a field. A `CompositePrimaryKey`'s fields are
concrete fields, with `is_primary_key(Material, f)` true.

### Undo

An app can record what one action writes and put it back later (`django-reversion`'s idea, organised around one action at a time):

```julia
data = recording() do rec
    plate.status = "done"; save!(plate)
    delete!(filter(Well; plate = plate, empty = true))
    recorded(rec)                  # JSON-ready: store it with the action, in a JSONField
end
undo_problem(data)                 # nothing, or why it can't be undone now (it's tried and rolled back)
undo_recorded!(data)               # puts it all back in one transaction, or throws UndoProblem
```

Every write inside `recording` is noted, whatever made it: `save!`, `update!`, `bulk_create`, `bulk_update`, `delete!` with its cascades and the links it empties, and many-to-many changes. An undo refuses, saying why, when a row it changed has been changed again since, when deleting what it made would take something made or changed since with it, or when a deleted row's place (a unique value) has been taken. Deleted rows come back with their own keys and `auto_now` stamps. `recording(; exclude = [AuditEntry])` leaves models out, and Juango's own bookkeeping (sessions, the admin log, content types, permissions) is never recorded. A receiver of `undoing_recorded` can redo what an app works out from the rows, since an undo's `update!` and `bulk_create` send no `post_save`. Rows made by `bulk_create` on MySQL have no ids to note, so an undo can't delete them.

### Model history (django-simple-history)

```julia
@model struct Sample
    code = CharField(max_length = 10, unique = true)
    status = CharField(max_length = 20)
    notes = TextField(blank = true)
    Meta(history = true)                           # or history = (excluded_fields = [:notes],)
end

set_change_reason!(s, "rechecked"); save!(s)      # every save and delete writes a record
with_history_user(user) do ... end                # or HistoryRequestMiddleware: the request's user
h = first(history(s))                              # its records, newest first (history(Sample): all of them)
h.history_type, h.history_date, h.history_user, h.history_change_reason, h.status
diff_against(h, prev_record(h)).changes           # [HistoryChange(:status, "new", "run")]
history_instance(h)                                # a Sample as it was then (unsaved)
revert!(h)                                         # save it as it was; a deleted one comes back
as_of(Sample, DateTime(2026, 1, 1))                # the Samples as they were then
```

`Meta(history = true)` gives the model a historical model, `HistoricalSample` (table `<app>_historicalsample`), which the ORM, the admin and migrations treat as any other model (run `makemigrations`). It has a copy of each field without unique, primary-key or foreign-key constraints, so a record outlives what it refers to (a file field becomes a `TextField` holding the file's name, a `CharField` with `SIMPLE_HISTORY_FILEFIELD_TO_CHARFIELD = true`). It also has the object's key as `history_object_id` (Juango keeps `id` for a model's own key; a natural key is copied as it is), plus `history_id`, `history_date`, `history_type` (`"+"`, `"~"`, `"-"`), `history_user` and `history_change_reason`. Records are written from `post_save` and `post_delete`, so `update!` and `bulk_create` write none: use `bulk_create_with_history`, `bulk_update_with_history(objs, [:status])`, `bulk_history_create(objs)`, or `create_historical_record!(obj, "~")` yourself. `without_history() do ... end` writes none, and so do `save_without_historical_record!(obj)` and the saves after `skip_history_when_saving!(obj)`; `SIMPLE_HISTORY_ENABLED = false` turns records off everywhere. `update_change_reason!(obj, "why")` gives the latest record a reason after the save, and `set_history_user!(obj, user)` names the user of an object's next records. In the admin, the object's History page lists its records, with the fields each one changed and a Revert button (for users who may change the object); `history_list_display = [:status, "Label" => h -> ...]` adds columns, `SIMPLE_HISTORY_REVERT_DISABLED = true` removes the revert, and `SIMPLE_HISTORY_ENFORCE_HISTORY_MODEL_PERMISSIONS = true` asks for the historical model's view (and change, to revert) permissions. The undo recorder leaves records alone, and an undo writes a record of its own.

Many-to-many fields named in `history = (m2m_fields = [:tags],)` are recorded: each record copies the field's rows into `Historical<Model>_tags` (`h.tags` are the record's rows), a change to the relation writes a `"~"` record, and `diff_against` reports a change of rows. An object as it was (`history_instance(h)`, `as_of`) has the record's rows (`o.tags` lists the objects they name, still existing ones, without a query), and `revert!(h)` puts them back too (rows naming an object deleted since are left out) before writing its record. `diff_against(new, old; foreign_keys_are_objs = true)` gives related objects rather than keys (a `DeletedObject` for one that's gone). `as_of(obj, date)` is one object as it was; `is_historic(obj)` tells such an object from a live one, and `to_historic(obj)` gives its record. A `HistoricForeignKey(Plate; ...)` (or `HistoricOneToOneField`) between two models with a history crosses time: from an object as it was, `s.plate` is the plate as it was at the same time (`as_of`'s date, or the record's), and `plate.samples` (the reverse side) the samples that pointed at it then, a `Vector` of objects as they were (a one-to-one's: one, or `nothing`); from live objects it's an ordinary foreign key. The signals `pre_create_historical_record` and `post_create_historical_record` (sender: the historical model; `instance`, `history_instance`, `history_date`, `history_user`, `history_change_reason`, `database`) come before and after each record is saved, and `pre_/post_create_historical_m2m_records` around its many-to-many rows.

The other history options are simple-history's: `custom_model_name` (a name, or a function of the model's), `table_name`, `app`, `history_id_field = UUIDField(default = uuid4)` (or `SIMPLE_HISTORY_HISTORY_ID_USE_UUID = true`), `history_change_reason_field = TextField(null = true)`, `user_model`, `history_user_id_field = IntegerField(null = true)` (a plain column instead of a foreign key, read with `history_user_of(h)` through `history_user_getter`/`history_user_setter`), `bases = [IPAddressBase]` (abstract models whose fields the historical model gets, to fill in a `pre_create_historical_record` receiver) and `inherit = true`: an abstract model's `Meta(history = (inherit = true,))` gives each model below it a history of its own, and a concrete model's gives its multi-table children one (without its `table_name`). Without `inherit`, an abstract model's history goes to none of them, with a warning, as simple-history's. `SIMPLE_HISTORY_DATE_INDEX` is `true` (an index on `history_date`), `false` or `"composite"` (one on the date and the object's key). The commands `populate_history [app.Model ...] [--auto] [--batchsize N]`, `clean_duplicate_history [app.Model ...] [--auto] [-m MINUTES] [--excluded_fields F ...] [--base-manager] [--dry]` (the objects of the model's default queryset, or every row with `--base-manager`; a deleted object's records aren't touched) and `clean_old_history [app.Model ...] [--auto] [--days 30] [--dry]` are simple-history's.

### Fixtures and serialization

```julia
s = Juango.serialize(:json, objects(Post); indent = 2)    # Django's format: [{"model": "blog.post", "pk": 1, "fields": {...}}]
for d in Juango.deserialize(:json, s)                     # also :jsonl (one object per line), :yaml and :xml
    save!(d)                                       # writes the row as it is, then its many-to-many values
end
Juango.dumpdata("blog"; output = "blog.json")      # manage.jl dumpdata blog --indent 2 --output blog.json (or .yaml, .xml)
Juango.loaddata("blog.json")                       # manage.jl loaddata initial_data  (searches FIXTURE_DIRS
Juango.load_fixtures("initial_data")               #  and each app's fixtures/ folder); in tests
```

Fixture files from Django's `dumpdata` (JSON, JSONL, YAML or XML) load as they are; `loaddata` picks the format from the extension (`.json`, `.jsonl`, `.yaml`/`.yml`, `.xml`). Fixtures can be gzipped (`x.json.gz`) or zipped (`x.json.zip`, a zip of one file); `loaddata("x.zip")` finds `x.json.zip` and the like. `.bz2`, `.lzma` and `.xz` fixtures are read through the `bzip2` and `xz` programs (on the PATH). `dumpdata(...; output = "x.json.gz")` (`--output`) writes a fixture compressed by its name's suffix, any of the five. YAML is read by YAML.jl (anchors and aliases too, as PyYAML's safe loader; no language-specific tags, and a timestamp is kept as its text, offset included, for the field to parse) and XML by libxml2 through EzXML.jl (no DTD loaded, no external entities). They're written as Django writes them: YAML in PyYAML's block style (lists as `- ` items, datetimes as `2006-06-16 11:00:00`, strings YAML would read as something else in single quotes; long strings aren't folded at 80 columns, as PyYAML's are), XML in Django's layout. Foreign keys and many-to-many values are ids, or natural keys with `natural_foreign = true` (`--natural-foreign`) for models that define them:

```julia
Juango.natural_key(t::Tag) = (t.name,)
Juango.get_by_natural_key(::Type{Tag}, name) = get(Tag; name = name)
```

`loaddata` runs in one transaction. Objects with a primary key replace the row with that key, and on PostgreSQL the id sequences then move past the loaded ids. `loaddata("x"; exclude = ["app", "app.Model"])` skips some models; a name found in two formats in one directory (`x.json` and `x.yaml`) is an error, as in Django. Objects are saved with `pre_save`/`post_save` getting `raw = true` (`raw` is false for ordinary saves). Data that can't be read throws `Juango.DeserializationError`, naming the object and the value (`(blog.post:pk=3) field_value was 'abc'`). `dumpdata("blog.Post"; primary_keys = [1, 2])` dumps just those objects. Serialized fields come in the model's order.

Formats of your own (Django's `SERIALIZATION_MODULES`): a module, NamedTuple or Dict with `serialize(objects; fields, natural_foreign, natural_primary, indent, kw...) -> String` and/or `deserialize(data; kw...)` (giving Django's "python" dictionaries, `Dict("model" => "blog.post", "pk" => 1, "fields" => Dict(...))`, or `DeserializedObject`s):

```julia
configure!(SERIALIZATION_MODULES = Dict("csv" => CsvSerializer))     # a Module, or "MyApp.CsvSerializer"
Juango.serialize(:csv, objects(Post)); Juango.dumpdata("blog"; format = :csv); Juango.loaddata("posts")   # finds posts.csv
Juango.register_serializer(:toml, (serialize = ..., deserialize = ...))    # or at run time; unregister_serializer(:xml)
```

They can replace a built-in format too. `Juango.serializer_formats()`, `get_public_serializer_formats()` (all but the internal `:python`, the dictionaries themselves: `serialize(:python, objs)`), `get_serializer(format)` and `get_deserializer(format)` are Django's; an unknown format is a `Juango.SerializerDoesNotExist`.

### Management commands

`runserver [host:]port`, `makemigrations`, `migrate`, `showmigrations`, `sqlmigrate`, `createsuperuser`, `changepassword`, `showurls`, `listurls`, `sqlschema`, `check`, `clearsessions`, `dumpdata`, `loaddata`, `flush`, `dbshell`, `inspectdb`, `squashmigrations`, `optimizemigration`, `diffsettings`, `sendtestemail`, `findstatic`, `remove_stale_contenttypes`, `test`, `testserver`, `shell`, `help`. Add your own with `Juango.register_command!("name", "help", args -> ...)`. An option a command doesn't have is refused with argparse's `Error: unrecognized arguments: --pks`, as Django's (the options every command takes, `--verbosity`, `--settings`, `--traceback`, `--no-color`, ..., are taken). `Juango.parse_flags(args, ("name", "dry-run"))` gives your own command that check.

Bash can complete commands and their options: add this to `~/.bashrc` (manage.jl answers when `JUANGO_AUTO_COMPLETE` is set, as Django's `DJANGO_AUTO_COMPLETE`; Julia's start-up makes it take a second or two):

```bash
_manage_jl() { COMPREPLY=( $(COMP_WORDS="${COMP_WORDS[*]}" COMP_CWORD=$COMP_CWORD JUANGO_AUTO_COMPLETE=1 julia --project manage.jl 2>/dev/null) ); }
complete -F _manage_jl -o default manage.jl
```

`call_command("createsuperuser", "--noinput", "--username=admin", "--email=a@b.c")` runs a command from code or a test, as Django's. Its prompts read lines from `stdin = "..."`, and `getpass = ["pw", "pw"]` answers its password prompts. Its output goes to `stdout` and `stderr` (IOBuffers by default). A command fails by throwing `CommandError("message")`. `call_command` lets that through; on the command line it prints `CommandError: message` and exits with status 1. For input and output inside your own commands, use `Juango.command_io()`, which has `stdin`, `stdout`, `stderr` and `getpass`.

- `createsuperuser` works as Django's. It asks for whatever is missing: the username (suggesting your system user name), the email, and the password twice. It asks a question again when the answer isn't valid, and offers to bypass the password validators. With `--noinput`, values come from the flags or from `JUANGO_SUPERUSER_USERNAME`, `JUANGO_SUPERUSER_EMAIL` and `JUANGO_SUPERUSER_PASSWORD`; without a password, the user gets an unusable one. Off a terminal it does nothing. Define `Juango.required_fields(::Type{Member}) = (:email, :phone)` to have it ask for more fields.
- `changepassword [username]` defaults to your system user. It asks for the new password twice and gives up after three failed attempts.

- `inspectdb [table ...]` writes `@model` definitions for existing tables, with `Meta(managed = false)` so migrations leave those tables alone. Check the field types it guesses. `--include-views` adds views, `--include-partitions` PostgreSQL's partitions of tables, and `--database` picks the database.
- Django's options, as Django has them: `dumpdata --pks 1,2` (one model), `-a/--all` (every row, not just the model's default queryset), `-e/--exclude` (repeatable), `-o/--output`; `loaddata -i/--ignorenonexistent`, `-e/--exclude app[.Model]`, `--app label` (that app's `fixtures/` only), and `loaddata --format json -` to read a fixture from stdin; `flush --database` and `createsuperuser --database`; `squashmigrations --squashed-name NAME`, `--no-optimize` and `--no-header`; `makemigrations --scriptable` (the report to stderr, the paths written to stdout) and `--no-header`; `runserver --nothreading` (one request at a time), `--nostatic` (no static files with DEBUG) and `--insecure` (static files without DEBUG), and `-6/--ipv6`.
- `startapp name --template DIR` makes the app from a template directory of your own, as Django's: `app_name` in file names becomes the name, a `.jl-tpl` suffix is dropped, and the `.jl` files (`-e/--extension jl,txt` for others, `-n/--name Procfile` for files by name) are rendered as templates with `app_name`, `app_directory`, `camel_case_app_name` and `juango_version`. Directories starting with `.` and `__pycache__` are left out, or with `-x/--exclude DIR` those named (and `.git`, `__pycache__`). `startproject(name; template = dir, extensions, files, exclude)` does the same for a project (`project_name`, ...). Templates are directories: download and unpack an archive first.
- `listurls` lists the URL patterns as Django 6.2's: route, view and name, sorted by route (`-u/--unsorted` keeps their order), `-p/--prefix /api /admin` keeps those starting so, and `-f/--format tabular|stacked|json`. (`showurls` is Juango's older, shorter list.)
- `testserver fixture ... [--addrport 7000] [-6]` runs the development server on a throwaway test database with those fixtures loaded, as Django's; what you change through the site is gone when it stops. `Juango.testserver(fixtures...; addrport)` from code.
- `deploy [--plan] [--fake]` runs deploy tasks: one-off jobs (data fixes, imports) that must run once on each database, declared with `deploy_task!("0001_fill_species"; app = "lab") do ... end` and recorded like migrations so they never run twice. A task returning `deploy_waiting("species.csv isn't uploaded yet")` is reported and tried again next time; one that throws rolls back and isn't recorded. Don't rename a task once it has run.
- `flush` empties every table Juango manages (asks first, unless `--noinput`).
- `dbshell` opens `sqlite3`, `psql` or `mysql` on the configured database. The password goes in the client's environment (`PGPASSWORD`, `MYSQL_PWD`), not its command line, and `dbshell -- args` passes arguments to the client.
- `shell -c "code"` (or code piped in) runs Julia with the installed models, `settings`, `connection_queries`, `reset_queries!`, `timezone_now` and `Functions` already bound, as Django's automatic imports. `-v 2` lists them, and `--no-imports` binds none. For an interactive session, start Julia with `julia --project -i manage.jl`.
- `test` runs `test/runtests.jl`, or else each `tests/test*.jl`, against a throwaway database and a throwaway `MEDIA_ROOT` (removed afterwards, so uploads made by tests don't pile up). `--coverage` runs them with Julia's coverage on and prints the lines covered per file of the project (the full report goes to `coverage/lcov.info`). `--update-snapshots` approves new output for `assert_matches_snapshot(name, output)`, which compares a report, page or export with its approved copy in `test/snapshots/` byte for byte, the safety net for a big refactor.
- `diffsettings [--all]` lists the settings that differ from the defaults. `sendtestemail you@example.com [--managers] [--admins]` checks the mail setup. `findstatic css/site.css` shows where a static file comes from. `remove_stale_contenttypes [--include-stale-apps]` deletes the content types of models that no longer exist, along with their permissions.

**System checks.** `check` runs every registered check. `--deploy` adds the deployment checks, and `--tag security,models` picks tags. `runserver` reports problems when it starts. Add your own checks:

```julia
Juango.register_check!(tags = [:billing]) do
    isempty(objects(Plan)) ? [Juango.CheckMessage(:warning, "No plans yet."; id = "billing.W001", hint = "Add one in the admin.")] : []
end
configure!(SILENCED_SYSTEM_CHECKS = ["billing.W001", "security.W004"])
```

`check --tag templates` parses every template of the project and its apps and reports syntax errors, unknown tags and filters with the closest known name (`invalid filter: 'uppr'; did you mean 'upper'?`), `{% url %}` names no pattern has, and `{% extends %}` / `{% include %}` of templates that don't exist (`templates.E101`–`E103`), so these turn up before a user finds them.

Juango's own checks use Django's ids where Django has the same check (`security.W004` for HSTS, `security.W009` for `SECRET_KEY`, `files.E001` for a `FILE_UPLOAD_TEMP_DIR` that doesn't exist, `security.W027` for `CSP.NONCE` without the `cp_csp` context processor, `urls.W010` for a `path()` route with an unmatched `<` or `>`, `staticfiles.E001`/`E002`/`W004` for `STATIC_DIRS` that isn't a list, contains `STATIC_ROOT` or names a directory that doesn't exist, and so on). Some go further than Django's: unknown and mistyped settings (`settings.W001`, `settings.E001`–`E004`), and text fields with `null = true` that aren't unique (`fields.W800`), which then have two kinds of blank, NULL and `""`.

## Deployment

**Precompiling Juango.** After installing or updating Juango, Julia precompiles it once: about 2.5 minutes on a 4-core desktop. Most of that runs a workload of requests, queries, templates, forms and admin pages, so the code they need is compiled ahead of time and a fresh process (a server, a test run, `manage.jl migrate`) doesn't compile it again; without the workload, precompiling takes about 30 s but each new process spends over a minute compiling on its first requests. Two settings help:
- `JULIA_IMAGE_THREADS` (in your shell's environment) sets how many threads write the compiled package. Julia uses half the cores by default; all of them cut the time from about 148 s to 118 s on a 4-core machine: `export JULIA_IMAGE_THREADS=$(nproc)`.
- To precompile without the workload (quicker updates, slower first requests; worth it only if you update Juango far more often than you start processes), add to the project's `LocalPreferences.toml`:

  ```toml
  [Juango]
  precompile_workload = false
  ```

**Starting fast.** A freshly started Julia compiles code the first time it runs it, so a new server answers its first requests slowly; the example blog takes 11 seconds from `runserver` to its first response. `manage.jl build` makes a system image of the project's packages (with PackageCompiler.jl, which it installs into a shared `@juango-build` environment the first time) while running a workload taken from the project. The workload requests every URL without parameters through the test client, against an in-memory copy of the schema, and parses every template:

```sh
julia --project manage.jl build                       # build/juango.so (.dylib on macOS, .dll on Windows)
julia --project manage.jl build --workload tests      # also run test/runtests.jl while compiling
julia --project manage.jl build --dry-run             # write the workload and print the command
julia --project -J build/juango.so manage.jl runserver 0.0.0.0:8000
```

With the image, the example blog answers its first request **3.1-3.6 s** after `runserver` starts, against **11.0 s** without it (Julia 1.13, a 4-core desktop; a second page then takes 70-90 ms either way). What's left of the 3 s is loading the 470 MB image and the project's own code, which is loaded, not compiled into the image.

Building takes 9-11 minutes and needs about **11 GB of free memory**. PackageCompiler compiles the image in one process that loads every package from source, and the example blog peaked at 10.9 GB with the heap-size hint `build` passes (12.1 GB without). On a smaller server, build on a 16 GB machine or a CI runner with the same OS, CPU family and Julia version, and copy `build/juango.so` across. Rebuild after changing the project's dependencies. Juango's own code is in the image too, so rebuild after upgrading Juango.

**Precompiling with the project's packages.** Juango's package image holds the code its workload compiled. But when the project loads other packages (XLSX, JSON, its own methods for `Base.show` or `Base.string`), some of their methods are more specific than ones that code calls, so Julia throws that code away and each new process compiles it again on its first requests. `manage.jl precompile` stops that without a system image. It writes a small package into `build/precompile`, which loads every package in the project's `Project.toml` and then runs Juango's workload, and precompiles it, so the code is compiled again with all the methods in place and kept in that package's image:

```sh
julia --project manage.jl precompile        # a few minutes, once per package update; no PackageCompiler, no extra memory
julia --project manage.jl runserver         # loads build/precompile first
```

Every `manage.jl` command loads it first, while the project's `Manifest.toml` is the one it was made for. After `Pkg.update`, or a new Julia or Juango, it's skipped with a warning until `precompile` runs again; it's never precompiled at start-up. A script or test run of your own can call `Juango.load_precompiled()` after loading its packages.

Before writing the package, `precompile` runs the project once in a new process under `--trace-compile`: `project.jl`, then `build`'s workload (an in-memory database with the project's schema, a request to each URL without parameters, each template), then the project's own `precompile_workload.jl` if it has one (a script run after project.jl; for example requests made with `Juango.Testing.Client` to pages that need a login or parameters). Of what that run compiled, the methods that involve only packages' types (field and model declarations, `Dict`s of strings, Juango's code over them) are compiled into the package too. The project's own types and functions live in Main, which no package image can hold, so code over them is still compiled in each process. Its output goes to `build/precompile/trace.log`; `precompile --no-trace` skips it.

On a LIMS project with about 60 models and the packages XLSX, XML, JSON, HTTP and ZipArchives:

| | load (`project.jl`) | first request (a 404) |
|---|---|---|
| no precompile package | 34 s | 19 s |
| `precompile` | 25 s | 0.3 s |

Its own pages still take 1-2 s the first time. The precompile itself took four and a half minutes. A system image (`build`, above) is faster still, but takes ten minutes and 11 GB to build.

**A standalone app.** `manage.jl build --app` goes one step further: `build/app` holds an executable named after the project, Julia's runtime and libraries, the compiled image, and a copy of the project's files, so it runs on a machine without Julia (of the same OS and CPU family). It's made with PackageCompiler's `create_app`, from a small wrapper package `build` writes into `build/app_src`, whose `julia_main` loads the project and runs its command line:

```sh
julia --project manage.jl build --app                 # build/app/bin/blog, build/app/lib, build/app/project
julia --project manage.jl build --app --cpu-target native   # for this machine's CPU only: less memory to build
build/app/bin/blog migrate
build/app/bin/blog runserver 0.0.0.0:8000             # any manage.jl command
JUANGO_PROJECT_DIR=/srv/blog build/app/bin/blog runserver   # run a project kept elsewhere
```

The project's code is still loaded when the app starts (as with `-J`), so a change to it needs no rebuild. A change to its dependencies or to Juango does.

The app answers its first request **3.2 s** after it starts, like the image. By default it's compiled for several x86-64 CPU types so it runs on other machines, which costs more memory to build than this 16 GB desktop could spare. `--cpu-target native` compiles it for the build machine's CPU only: the example blog's app then took 26 minutes and peaked at 11.2 GB, and is 920 MB on disk. Build the portable default on a bigger machine or a CI runner, or use `native` when the app will run on the same kind of CPU it was built on.

**Running in production.** Set `DEBUG = false`, a long random `SECRET_KEY` and `ALLOWED_HOSTS`, run `manage.jl check --deploy`, and put the server behind a reverse proxy that terminates TLS and serves static and media files. A `startproject` project reads them from the environment (or a `.env` file) as `DEBUG`, `SECRET_KEY` and `ALLOWED_HOSTS`; its committed key starts with `juango-insecure-` and is used only while DEBUG is on, so production fails to start without a `SECRET_KEY` of its own:

```ini
# /etc/systemd/system/blog.service
[Service]
WorkingDirectory=/srv/blog
Environment=DEBUG=false SECRET_KEY=... ALLOWED_HOSTS=blog.example.com JULIA_NUM_THREADS=auto,1
ExecStart=/usr/local/bin/julia --project -J build/juango.so manage.jl runserver 127.0.0.1:8000
Restart=always
User=www-data
```

**Threads, memory and garbage collection.** One Juango process serves the whole machine, unlike Django's worker processes:
- **Threads:** `--threads=auto,1` (or `JULIA_NUM_THREADS=auto,1`): worker threads for the views, plus the interactive thread the server answers connections on. More threads than cores doesn't help.
- **Memory:** a process starts at about 450 MB (bare Julia is 230 MB, and Juango's compiled code most of the rest), and under load the heap grows by a few hundred MB above the data actually live (20-60 MB for the benchmark app), because Julia collects lazily. The benchmark app peaked at 0.5-0.65 GB under 32 connections.
- **`--heap-size-hint`** makes the collector work harder as the heap nears the hint. Only use it to keep a process inside a memory limit, and leave plenty of room: a hint close to what's live makes every collection a full one (in the benchmark, `--heap-size-hint=150M` cut throughput by three-quarters). 1-2 GB is a sensible ceiling for a typical app.
- **Tail latency:** collections stop every thread for a few milliseconds, so a busy server's p99 is several times its median (see `benchmarks/README.md`). The fewer objects a view allocates (`values_list` instead of whole objects, `only`, paginating big lists), the fewer collections. `--gcthreads` didn't help in the benchmark.

```nginx
location /static/ { alias /srv/blog/staticfiles/; }     # manage.jl collectstatic
location /media/  { alias /srv/blog/media/; }
location / {
    proxy_pass http://127.0.0.1:8000;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-Proto $scheme;        # with SECURE_PROXY_SSL_HEADER
    proxy_http_version 1.1;                            # WebSockets:
    proxy_set_header Upgrade $http_upgrade; proxy_set_header Connection "upgrade";
}
```

```dockerfile
FROM julia:1.12
WORKDIR /app
COPY . .
RUN julia --project -e 'using Pkg; Pkg.instantiate()' && julia --project manage.jl build
EXPOSE 8000
CMD ["julia", "--project", "-J", "build/juango.so", "manage.jl", "runserver", "0.0.0.0:8000"]
```

**Logging requests.** `runserver` logs a line for each request to the `juango.server` logger, which the default logging writes to stderr (see Logging; a `LOGGING` of your own needs `"disable_existing_loggers" => false`, or a `juango.server` logger, to keep it). `ACCESS_LOG = false` turns that off, for example behind a proxy that logs requests itself.

**Performance.** `benchmarks/` has the same small app in Juango and Django, plus a script that measures both: throughput, latency, start-up time and memory. On a 4-core desktop, Juango served 3-12x as many requests per second as Django under gunicorn, depending on the page. It takes about 7 s to start without a system image (Django: under a second), its first request to each page takes 70-200 ms, and its one process uses 0.5-0.65 GB against 165-300 MB for Django's four workers. See `benchmarks/README.md` for the numbers.

## Settings

Set them with `configure!(...)` and read them with `settings.NAME`. Request limits:
- `DATA_UPLOAD_MAX_MEMORY_SIZE`: 2.5 MB, for bodies that aren't file uploads.
- `DATA_UPLOAD_MAX_NUMBER_FIELDS`: 1000 GET and POST parameters.
- `DATA_UPLOAD_MAX_NUMBER_FILES`: 100 files in one request.
- `FILE_UPLOAD_MAX_SIZE`: 100 MB, for multipart uploads, which Juango holds in memory.

A request over a limit gets 400 Bad Request; `nothing` turns a limit off. `runserver` drops clients that take more than `SERVER_READ_HEADER_TIMEOUT` seconds (10) to send their headers, and kept-alive connections idle for `SERVER_IDLE_TIMEOUT` seconds (120). `SERVER_READ_TIMEOUT` limits reading a whole request (off by default, so slow uploads, server-sent events and WebSockets work).

`ALLOWED_HOSTS` is checked with `DEBUG` on too: the default allows only `localhost`, `127.0.0.1` and `[::1]`. An empty list in `DEBUG` allows any `*.localhost` name as well. This keeps other sites from reaching a development server through DNS rebinding. Add your machine's name or address to reach it from elsewhere. The main ones: `DEBUG`, `SECRET_KEY`, `DATABASE` (a SQLite path, `":memory:"`, a `scheme://` URL, or a backend instance), `INSTALLED_APPS`, `APP_DIRS`, `ROOT_URLCONF`, `TEMPLATE_DIRS`, `STATIC_URL`, `STATIC_DIRS`, `STATIC_ROOT`, `ALLOWED_HOSTS`, `MIDDLEWARE`, `CONTEXT_PROCESSORS`, `LOGIN_URL`, `LOGIN_REDIRECT_URL`, `APPEND_SLASH`, `SESSION_COOKIE_AGE`, `PASSWORD_ITERATIONS`, `SQL_DEBUG`. Any extra keyword becomes a custom setting.

### Misspelled and mistyped settings

Django ignores `DEBG = False` without a word. Juango knows every setting it reads, so:
- **`configure!` warns** in DEBUG, once per name, when a name is a letter or two away from a known one: `Unknown setting ALLOWED_HOST: did you mean ALLOWED_HOSTS?`
- **`manage.jl check`** (and `runserver` when it starts) reports every unknown setting as `settings.W001`, with the closest known name.
- **The same check catches wrong types:**
  - a true/false setting given anything else (`DEBUG = "false"` from an environment variable): `settings.E001`;
  - a list setting given a string (`ALLOWED_HOSTS = "example.com"`, read as a list of characters): `settings.E002`;
  - a number setting given a string: `settings.E003`;
  - a `DATABASE` (or `DATABASES` entry) that isn't a path, a URL with a known scheme or a backend: `settings.E004`.

Declare your own settings so they aren't reported, optionally with defaults that `settings.NAME` returns until a project sets them:

```julia
declare_settings!(:BLOG_PAGE_SIZE => 20, :BLOG_API_KEY)      # a library or project
const BLOG = App("blog"; settings = Dict(:BLOG_PAGE_SIZE => 20))
configure!(EXTRA_SETTINGS = [:MY_FLAG, "ACME_*"])           # or list them (* for a prefix)
```


### Settings from the environment

What changes between deployments (secrets, the database, `DEBUG`) can come from environment
variables or a `.env` file kept out of version control, as with django-environ. The
`settings.jl` that `startproject` writes does this:

```julia
using Juango.Environ
read_env(joinpath(BASE_DIR, ".env"))                    # KEY=value lines; variables already set win

configure!(;
    DEBUG = env("DEBUG", Bool; default = false),        # true/on/yes/1, false/off/no/0
    SECRET_KEY = env("SECRET_KEY"),                      # no default: a clear error if it's missing
    ALLOWED_HOSTS = env("ALLOWED_HOSTS", Vector{String}; default = ["localhost"]),   # "a.com,b.com"
    DATABASE = env_db(; default = "sqlite:///db.sqlite3"),         # DATABASE_URL=postgresql://u:p@host/db
    CACHES = Dict("default" => env_cache(; default = "locmem://")), # CACHE_URL=redis://host:6379/0?timeout=60
    env_email(; default = "consolemail://")...,                    # EMAIL_URL=smtp+tls://user:pass@host
)
```

- **`env(name, T; default)`** reads `String`, `Bool`, numbers, `Vector{T}` (comma-separated), `Dict{K,V}` (`k=v,k2=v2`) and `Any` (JSON).
- **`.env` files** take comments, `export`, single quotes (taken as they are), double quotes (with escapes) and `${OTHER}` expansion.
- **`env_db`** accepts django-environ's scheme names (`psql`, `pgsql`, `postgis`, `mysql2`, `sqlite3`).
## Differences from Django (current limitations)

- **SQLite, PostgreSQL and MySQL/MariaDB.** Postgres and MySQL use a connection pool; SQLite uses one connection behind a lock.
- **Swappable user models** can be switched after the first `migrate` with `swap_user_model` (Django has no supported way).
- `runserver` is HTTP.jl's server. It speaks HTTP/1.1 and HTTP/2 (cleartext with prior knowledge, or negotiated over TLS), and serves HTTPS with `runserver 8443 --cert cert.pem --key key.pem` (or `runserver(...; certfile, keyfile)`). WebSockets need HTTP/1.1, which browsers use for them anyway. It is fine for development and small deployments. For production, put it behind a reverse proxy, set `DEBUG=false`, set a real `SECRET_KEY` and `ALLOWED_HOSTS`, and run `manage.jl check --deploy`.

## Layout

```
src/
  Juango.jl     the module: includes, in dependency order
  api.jl        the public API: exports, public names, Juango.Testing / Postgres
  core/         settings, utils, Decimal, apps, signals, signing, logging, cache, mail, files,
                async helpers, management commands
  http/         Request and responses, URLs, middleware, security, views, streaming,
                HTTP caching, the request handler and server
  template/     the template engine (engine, tags, filters), tag libraries, humanize
  i18n/         translations, time zones, the JavaScript catalog
  db/           connection.jl (the backend interface), backends/, orm/ (fields, models,
                lookups, SQL compiler, QuerySet, bulk operations, instances, many-to-many),
                expressions, schema, constraints, migrations/, fixtures, database tools
  forms/        forms, formsets, media and widgets
  contrib/      auth/, admin/, sessions, messages, contenttypes, flatpages, sites,
                sitemaps, feeds, tasks, staticfiles, gis
  testing/      the test client and testing helpers for your own apps
  assets/       built-in templates, translations, migrations and data
ext/            optional integrations loaded on demand (MySQL, Mustache)
test/           Juango's own test suite: setup.jl + one file per area
examples/blog/  a complete example app
```

Run the tests with `julia --project -e 'using Pkg; Pkg.test()'`. The files run in four groups, one process per group and two groups at a time (`JUANGO_TEST_JOBS` changes that); the whole suite takes about four minutes on SQLite, five on Postgres or MariaDB, and needs about 2 GB of memory. Run one part with `julia --project=test test/orm.jl`; the parts are `templates`, `orm`, `forms`, `views`, `admin`, `services`, `db` and `migrations`. `JUANGO_TEST_DATABASE` picks the database: unset for in-memory SQLite, or a `postgresql://` or `mysql://` URL.

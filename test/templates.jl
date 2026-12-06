# templates: julia --project=test test/templates.jl   (JUANGO_TEST_DATABASE picks the database; see setup.jl)
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

@testset "templates: variables & filters" begin
    @test tr("Hi {{ name }}!", Dict("name" => "Ann")) == "Hi Ann!"
    @test tr("{{ x }}", Dict("x" => "<b>")) == "&lt;b&gt;"
    @test tr("{{ x|safe }}", Dict("x" => "<b>")) == "<b>"
    @test tr("{% autoescape off %}{{ x }}{% endautoescape %}", Dict("x" => "<b>")) == "<b>"
    @test tr("{{ a.b.c }}", Dict("a" => Dict("b" => Dict(:c => 3)))) == "3"
    @test tr("{{ xs.1 }}", Dict("xs" => [10, 20, 30])) == "20"
    @test tr("{{ t.name }}", Dict("t" => (name = "nt",))) == "nt"
    @test tr("[{{ missing }}][{{ missing.deep }}]") == "[][]"
    @test tr("{{ s|upper }} {{ s|lower }} {{ s|title }} {{ s|length }}", Dict("s" => "hello World")) == "HELLO WORLD hello world Hello World 11"
    @test tr("{{ x|default:\"none\" }}", Dict("x" => "")) == "none"
    @test tr("{{ xs|join:\", \" }}", Dict("xs" => ["a", "<b>"])) == "a, &lt;b&gt;"
    @test tr("{{ s|truncatechars:5 }}", Dict("s" => "abcdefgh")) == "abcd…"
    @test tr("{{ n }} item{{ n|pluralize }}", Dict("n" => 2)) == "2 items"
    @test tr("{{ n|pluralize:\"y,ies\" }}", Dict("n" => 1)) == "y"
    @test tr("{{ a|add:2 }} {{ s|add:\"x\" }}", Dict("a" => 3, "s" => "a")) == "5 ax"
    @test tr("{{ d|date:\"Y-m-d H:i\" }} {{ d|date:\"D, j M\" }}", Dict("d" => DateTime(2024, 3, 5, 14, 7))) == "2024-03-05 14:07 Tue, 5 Mar"
    @test tr("{{ s|linebreaksbr }}", Dict("s" => "a\n<b>")) == "a<br>&lt;b&gt;"
    @test tr("{{ s|slugify }}", Dict("s" => "Héllo, World!")) == "hello-world"
    @test tr("{{ x|floatformat:2 }} {{ y|floatformat }}", Dict("x" => 3.14159, "y" => 2.0)) == "3.14 2"
    @test tr("{{ b|yesno:\"on,off\" }}", Dict("b" => false)) == "off"
    @test tr("{{ xs|first }}-{{ xs|last }}", Dict("xs" => [1, 2, 3])) == "1-3"
    @test tr("{{ xs|slice:\":2\"|join:\"\" }}", Dict("xs" => ["a", "b", "c"])) == "ab"
    @test tr("{{ \"lit\" }} {{ 42 }}") == "lit 42"
    Juango.register_filter!("shout", (v, _) -> uppercase(string(v)) * "!")
    @test tr("{{ w|shout }}", Dict("w" => "hey")) == "HEY!"
    @test_throws Juango.TemplateSyntaxError Template("{{ x|nosuchfilter }}")
    @test_throws Juango.TemplateSyntaxError Template("{% if x %}unclosed")
    @test_throws Juango.TemplateSyntaxError Template("{% bogus %}")
end

@testset "templates: tags" begin
    @test tr("{% if a %}A{% elif b %}B{% else %}C{% endif %}", Dict("a" => false, "b" => true)) == "B"
    @test tr("{% if n > 2 and not flag %}yes{% endif %}", Dict("n" => 3, "flag" => false)) == "yes"
    @test tr("{% if x in xs %}in{% endif %}{% if y not in xs %}out{% endif %}", Dict("x" => 1, "y" => 9, "xs" => [1, 2])) == "inout"
    @test tr("{% if s == \"a\" or s == \"b\" %}ok{% endif %}", Dict("s" => "b")) == "ok"
    @test tr("{% if xs|length >= 2 %}long{% endif %}", Dict("xs" => [1, 2])) == "long"
    @test tr("{% if x is None %}none{% endif %}", Dict("x" => nothing)) == "none"
    @test tr("{% for x in xs %}{{ forloop.counter }}:{{ x }}{% if not forloop.last %},{% endif %}{% endfor %}", Dict("xs" => ["a", "b"])) == "1:a,2:b"
    @test tr("{% for x in xs %}x{% empty %}empty{% endfor %}", Dict("xs" => [])) == "empty"
    @test tr("{% for k, v in d.items %}{{ k }}={{ v }}{% endfor %}", Dict("d" => Dict("a" => 1))) == "a=1"
    @test tr("{% for x in xs reversed %}{{ x }}{% endfor %}", Dict("xs" => [1, 2, 3])) == "321"
    @test tr("{% for a, b in ps %}{{ a }}{{ b }};{% endfor %}", Dict("ps" => [(1, 2), (3, 4)])) == "12;34;"
    @test tr("{% for r in rows %}{% for c in r %}{{ forloop.parentloop.counter }}{{ c }}{% endfor %}{% endfor %}", Dict("rows" => [[1], [2]])) == "1122"
    @test tr("{% with total=a|add:b %}{{ total }}{% endwith %}", Dict("a" => 1, "b" => 2)) == "3"
    @test tr("{% for x in xs %}{% cycle 'odd' 'even' %} {% endfor %}", Dict("xs" => 1:3)) == "odd even odd "
    @test tr("{% firstof a b \"z\" %}", Dict("a" => "", "b" => nothing)) == "z"
    @test tr("a{# hidden #}b{% comment %}gone{{ x }}{% endcomment %}c") == "abc"
    @test tr("{% verbatim %}{{ raw }}{% if %}{% endverbatim %}") == "{{ raw }}{% if %}"
    @test tr("{% spaceless %}<p>\n  <a>x</a>\n</p>{% endspaceless %}") == "<p><a>x</a></p>"
    @test tr("{% load static %}{% static 'css/a.css' %}") == "/static/css/a.css"
    @test tr("{% url 'article_detail' id=5 %}|{% url 'blog:detail_slug' 3 'hi' %}") == "/articles/5/|/blog/3/hi/"
    @test tr("{% url 'home' as home %}[{{ home }}]") == "[/]"
    @test tr("{% csrf_token %}", Dict("csrf_token" => "abc")) == "<input type=\"hidden\" name=\"csrfmiddlewaretoken\" value=\"abc\">"
    @test render_to_string("child.html", Dict("name" => "<Bob>")) ==
          "<html><title>Child|Mid|Site</title><body>Hello &lt;Bob&gt;[part 7 &lt;Bob&gt;]</body></html>"
    @test render_to_string("base.html") == "<html><title>Site</title><body>BASE</body></html>"
end

@testset "templates: more tags, filters and libraries" begin
    # ifchanged / regroup
    @test tr("{% for x in xs %}{% ifchanged %}[{{ x }}]{% endifchanged %}{% endfor %}", Dict("xs" => [1, 1, 2, 2, 1])) == "[1][2][1]"
    @test tr("{% for x in xs %}{% ifchanged x.a %}{{ x.a }}:{% else %}-{% endifchanged %}{% endfor %}",
             Dict("xs" => [Dict("a" => 1), Dict("a" => 1), Dict("a" => 2)])) == "1:-2:"
    @test tr("{% for r in rows %}{% for x in r %}{% ifchanged %}{{ x }}{% endifchanged %}{% endfor %};{% endfor %}",
             Dict("rows" => [[1, 1], [1, 2]])) == "1;12;"                 # starts afresh in each loop
    people = [Dict("n" => "a", "c" => "X"), Dict("n" => "b", "c" => "X"), Dict("n" => "c", "c" => "Y")]
    @test tr("{% regroup ps by c as g %}{% for grp in g %}{{ grp.grouper }}={% for p in grp.list %}{{ p.n }}{% endfor %};{% endfor %}",
             Dict("ps" => people)) == "X=ab;Y=c;"
    @test tr("{% regroup ps by c|lower as g %}{{ g.0.grouper }}{{ g|length }}", Dict("ps" => people)) == "x2"

    # widthratio, templatetag, lorem, filter, resetcycle, debug
    @test tr("{% widthratio 175 200 100 %} {% widthratio v 0 100 %} {% widthratio 1 3 100 as w %}[{{ w }}]", Dict("v" => 5)) == "88 0 [33]"
    @test tr("{% templatetag openblock %} {% templatetag closevariable %} {% templatetag opencomment %}") == "{% }} {#"
    @test tr("{% lorem 3 w %}") == "lorem ipsum dolor" && startswith(tr("{% lorem %}"), "Lorem ipsum dolor sit amet")
    @test length(split(tr("{% lorem 30 w random %}"))) == 30 && count("<p>", tr("{% lorem 3 p %}")) == 3
    @test tr("{% filter upper|cut:'X' %}ax <b> {{ s }}{% endfilter %}", Dict("s" => "<i>")) == "A <B> &LT;I&GT;"
    @test_throws TemplateSyntaxError Template("{% filter escape %}x{% endfilter %}")
    @test tr("{% for x in xs %}{% cycle 'a' 'b' 'c' as c silent %}{{ c }}{% if x == 2 %}{% resetcycle c %}{% endif %}{% endfor %}",
             Dict("xs" => [1, 2, 3, 4])) == "abab"
    @test tr("{% for x in xs %}{% cycle 'a' 'b' 'c' %}{% resetcycle %}{% endfor %}", Dict("xs" => [1, 2])) == "aa"
    @test occursin("secret =&gt; &quot;&lt;b&gt;&quot;", tr("{% debug %}", Dict("secret" => "<b>")))

    # querystring
    req = Request("GET", "/list/?page=2&tag=a&tag=b&q=x")
    qs(src, d = Dict{String,Any}()) = render(Template(src), d; request = req)
    @test qs("{% querystring %}") == "?page=2&amp;q=x&amp;tag=a&amp;tag=b"
    @test qs("{% querystring page=3 q=None %}") == "?page=3&amp;tag=a&amp;tag=b"
    @test qs("{% querystring tag=tags new='a b' as u %}<a href=\"{{ u }}\">", Dict("tags" => ["z"])) ==
          "<a href=\"?page=2&amp;q=x&amp;tag=z&amp;new=a%20b\">"
    @test qs("{% querystring d page=1 %}", Dict("d" => Dict("only" => "1"))) == "?only=1&amp;page=1"
    @test_throws Juango.TemplateSyntaxError tr("{% querystring a=1 %}")      # (no request: an error, as Django's)

    # partials
    @test tr("{% partialdef card %}<b>{{ x }}</b>{% endpartialdef %}{% partial card %}{% with x=2 %}{% partial card %}{% endwith %}",
             Dict("x" => 1)) == "<b>1</b><b>2</b>"
    @test tr("{% partialdef card inline %}<b>{{ x }}</b>{% endpartialdef card %}!", Dict("x" => 1)) == "<b>1</b>!"
    @test_throws TemplateSyntaxError tr("{% partial nope %}")
    write(joinpath(TPL, "partials.html"), "A{% partialdef row %}<tr>{{ v }}</tr>{% endpartialdef %}B{% include 'partials.html#row' with v=1 %}")
    @test render_to_string("partials.html", Dict("v" => 0)) == "AB<tr>1</tr>"
    @test render_to_string("partials.html#row", Dict("v" => 5)) == "<tr>5</tr>"
    @test_throws Juango.TemplateDoesNotExist get_template("partials.html#nope")

    # filters
    @test tr("{{ s|phone2numeric }}", Dict("s" => "1-800-COLLECT")) == "1-800-2655328"
    @test tr("{{ 123|get_digit:1 }}{{ 123|get_digit:3 }}{{ 123|get_digit:4 }}{{ 'x'|get_digit:1 }}") == "310x"
    @test tr("{% autoescape off %}{{ s|addslashes }} {{ j|escapejs }}{% endautoescape %}", Dict("s" => "I'm \"x\"", "j" => "a'b<c>\n")) ==
          "I\\'m \\\"x\\\" a\\u0027b\\u003Cc\\u003E\\u000A"
    @test tr("{{ l|unordered_list }}", Dict("l" => ["States", ["Kansas", ["Lawrence", "Topeka"], "<Illinois>"]])) ==
          "\t<li>States\n\t<ul>\n\t\t<li>Kansas\n\t\t<ul>\n\t\t\t<li>Lawrence</li>\n\t\t\t<li>Topeka</li>\n\t\t</ul>\n\t\t</li>\n\t\t<li>&lt;Illinois&gt;</li>\n\t</ul>\n\t</li>"
    @test tr("{{ s|wordwrap:5 }}", Dict("s" => "Joel is a slug")) == "Joel\nis a\nslug"
    h = Dict("h" => "<p>Joel is a <b>slug</b> &amp; more</p>")
    @test tr("{{ h|safe|truncatechars_html:7 }}", h) == "<p>Joel i…</p>"
    @test tr("{{ h|safe|truncatewords_html:4 }}", h) == "<p>Joel is a <b>slug</b> …</p>"      # (after the tag closes, as Django's)
    @test tr("{{ h|safe|truncatewords_html:9 }}", h) == h["h"]
    @test tr("{{ s|safe|truncatechars_html:4 }}", Dict("s" => "<i>héllo</i>")) == "<i>hél…</i>"
    @test tr("{{ u|urlizetrunc:15 }}", Dict("u" => "see http://example.com/a/long/path")) ==
          "see <a href=\"http://example.com/a/long/path\" rel=\"nofollow\">http://example…</a>"
    # (as Django's: two adjacent units at most, a no-break space between number and unit)
    @test startswith(tr("{{ d|timeuntil }}", Dict("d" => now() + Day(3) + Hour(1))), "3\u00a0days")
    @test tr("{{ d|timeuntil:ref }}", Dict("d" => DateTime(2024, 1, 10), "ref" => DateTime(2024, 1, 1))) == "1\u00a0week, 2\u00a0days"
    @test tr("{{ s|iriencode }}", Dict("s" => "?a=1&b=x y/é")) == "?a=1&amp;b=x%20y/%C3%A9"
    @test tr("{{ l|escapeseq|join:',' }}", Dict("l" => ["<a>", "b"])) == "&lt;a&gt;,b"
    @test tr("{{ s|linenumbers }}", Dict("s" => "a\n<b>")) == "1. a\n2. &lt;b&gt;"
    @test tr("{{ s|center:7 }}|{{ s|ljust:5 }}|{{ s|rjust:5 }}|{{ l|slice:'1:' }}|{{ l|slice:'-2:' }}|{{ l|slice:':2' }}",
             Dict("s" => "ab", "l" => [1, 2, 3])) == "  ab   |ab   |   ab|[2, 3]|[2, 3]|[1, 2]"

    # custom tag libraries
    lib = TagLibrary("testtags")
    greet(name; punct = "!") = "Hello $name$punct"
    simple_tag!(greet, lib, "greet")
    simple_tag!((ctx, k) -> string(ctx[k], "!"), lib, "shout_var"; takes_context = true)
    simple_tag!(() -> mark_safe("<hr>"), lib, "rule")
    write(joinpath(TPL, "inc_item.html"), "<li>{{ n }}{{ v }}</li>")
    inclusion_tag!(n -> Dict("n" => 2n), lib, "item", "inc_item.html")
    filter!((v, _) -> string(v) * "?", lib, "huh")
    @test tr("{% load testtags %}{% greet 'Ann' %} {% greet '<x>' punct='?' %} {% greet 'B' as g %}[{{ g }}] {% shout_var 'v' %} {% item 21 %}{% rule %}",
             Dict("v" => 7)) == "Hello Ann! Hello &lt;x&gt;? [Hello B!] 7! <li>42</li><hr>"
    @test_throws TemplateSyntaxError Template("{% greet 'Ann' %}")          # not loaded
    @test tr("{% load greet from testtags %}{% greet 'Z' %}") == "Hello Z!"
    @test_throws TemplateSyntaxError Template("{% load rule2 from testtags %}")
    @test_throws TemplateSyntaxError Template("{% load nolib %}")
    @test tr("{% load static testtags %}{{ 'x'|huh }}") == "x?"
    @test tr("{% load huh from testtags %}{{ 'x'|huh }}") == "x?"
    # library filters need {% load %}, in each template (an included template loads its own)
    err = try Template("{{ 'x'|huh }}"); "" catch e; sprint(showerror, e) end
    @test occursin("invalid filter: 'huh'", err) && occursin("{% load testtags %}", err)
    @test_throws TemplateSyntaxError Template("{{ 5|intcomma }}")
    write(joinpath(TPL, "inc_huh.html"), "{{ 'y'|huh }}")
    @test_throws TemplateSyntaxError tr("{% load testtags %}{% include 'inc_huh.html' %}")
    @test tr("{% load i18n %}{% load trans from i18n %}{% load intcomma from humanize %}{{ 1234|intcomma }}") == "1,234"
    @test_throws TemplateSyntaxError Template("{% load nope from humanize %}")

    # where syntax errors are
    write(joinpath(TPL, "bad_syntax.html"), "line one\n{% if x %}\n{% for %}\n{% endif %}")
    err = try get_template("bad_syntax.html"); nothing catch e; e end
    @test err isa TemplateSyntaxError && err.line == 3 && err.origin == joinpath(TPL, "bad_syntax.html") &&
          occursin("in template 'bad_syntax.html' ($(joinpath(TPL, "bad_syntax.html"))), line 3", err.msg)
    page = Juango.template_error_html(err)
    @test occursin("error at line 3", page) && occursin("<tr class=\"hl\"><td class=\"muted\">3</td><td><code>{% for %}</code>", page)
end

@testset "urls" begin
    m = resolve("/articles/12/")
    @test m.view isa Function && m.kwargs == Dict(:id => 12) && m.url_name == "article_detail"
    m = resolve("/blog/4/my-post/")
    @test m.kwargs == Dict(:id => 4, :slug => "my-post") && m.namespace == "blog" && m.view_name == "blog:detail_slug"
    @test resolve("/articles/abc/") === nothing
    @test resolve("/files/a/b/c.txt").kwargs[:rest] == "a/b/c.txt"
    @test reverse_url("article_detail"; id = 7) == "/articles/7/"
    @test reverse_url("blog:detail_slug", 1, "x") == "/blog/1/x/"
    @test reverse_url("blog:list"; query = Dict("page" => 2)) == "/blog/?page=2"
    @test reverse_url("files"; rest = "a b/c") == "/files/a%20b/c"
    @test_throws Juango.NoReverseMatch reverse_url("nope")
    @test_throws Juango.NoReverseMatch reverse_url("article_detail"; id = "abc")
end

@testset "humanize" begin
    h(src, d = Dict{String,Any}()) = tr("{% load humanize %}" * src, d)
    @test h("{{ 1234567|intcomma }} {{ 999|intcomma }} {{ -45000|intcomma }} {{ 1234.5|intcomma }} {{ '12345'|intcomma }}") ==
          "1,234,567 999 -45,000 1,234.5 12,345"
    @test with_language(() -> h("{{ 1234567|intcomma }}"), "de") == "1.234.567"
    @test h("{{ 999999|intword }} {{ 1000000|intword }} {{ 1200000|intword }} {{ 3400000000|intword }}") ==
          "999999 1.0 million 1.2 million 3.4 billion"
    @test h("{{ 1|apnumber }} {{ 9|apnumber }} {{ 10|apnumber }} {{ 'x'|apnumber }}") == "one nine 10 x"
    @test h("{% for n in ns %}{{ n|ordinal }} {% endfor %}", Dict{String,Any}("ns" => [1, 2, 3, 4, 11, 12, 13, 21, 22, 101, 111])) ==
          "1st 2nd 3rd 4th 11th 12th 13th 21st 22nd 101st 111th "
    today = Date(now())
    d = Dict{String,Any}("t" => today, "y" => today - Day(1), "m" => today + Day(1), "o" => Date(2020, 3, 5))
    @test h("{{ t|naturalday }} {{ y|naturalday }} {{ m|naturalday }} {{ o|naturalday:'Y-m-d' }}", d) == "today yesterday tomorrow 2020-03-05"
    n = now()
    d = Dict{String,Any}("a" => n, "b" => n - Second(30), "c" => n - Minute(1) - Second(5), "e" => n - Minute(14) - Second(1),
                         "f" => n - Hour(1) - Second(1), "g" => n - Hour(5) - Second(1), "i" => n - Day(3) - Second(1),
                         "j" => n + Minute(10) + Second(5), "k" => n + Day(2) + Second(5))
    out = split(h("{{ a|naturaltime }}|{{ b|naturaltime }}|{{ c|naturaltime }}|{{ e|naturaltime }}|{{ f|naturaltime }}|{{ g|naturaltime }}|{{ i|naturaltime }}|{{ j|naturaltime }}|{{ k|naturaltime }}", d), '|')
    nb = "\u00a0"               # (a no-break space between a number and its unit, as Django's)
    @test out[1] in ("now", "a second ago") && out[2] in ("30$(nb)seconds ago", "31$(nb)seconds ago")
    @test out[3:7] == ["a minute ago", "14$(nb)minutes ago", "an hour ago", "5$(nb)hours ago", "3$(nb)days ago"]
    @test out[8] in ("10$(nb)minutes from now", "9$(nb)minutes from now") && out[9] == "2$(nb)days from now"
end

@testset "escaping and lookups" begin
    @test Juango.escape_html("plain") === "plain"
    @test Juango.escape_html("<a href=\"x\">&'</a>") == "&lt;a href=&quot;x&quot;&gt;&amp;&#x27;&lt;/a&gt;"
    @test sprint(io -> Juango.escape_html(io, "é<b>")) == "é&lt;b&gt;"
    @test tr("{{ s|escape }}", Dict("s" => mark_safe("<b>"))) == "<b>"                     # not escaped twice
    @test tr("{{ s|force_escape }}", Dict("s" => mark_safe("<b>"))) == "&lt;b&gt;"
    @test tr("{{ n }} {{ f }} {{ b }}", Dict("n" => 3, "f" => 1.5, "b" => true)) == "3 1.5 True"      # (Python's str, as Django's)
    @test tr("{% for x in xs %}{{ forloop.counter }}/{{ forloop.revcounter0 }}{% if forloop.last %}.{% endif %}{% endfor %}",
             Dict("xs" => [1, 2])) == "1/12/0."
    @test tr("{% for x in xs %}{% for y in xs %}{{ forloop.parentloop.counter }}{{ forloop.counter }} {% endfor %}{% endfor %}",
             Dict("xs" => [1, 2])) == "11 12 21 22 "
    @test tr("{{ d.items.0.value }} {{ v.1 }} {{ v.9 }}", Dict("d" => Dict("k" => "val"), "v" => [10, 20])) == "val 20 "
    @test Juango.header_eq("Content-Type", "content-type") && !Juango.header_eq("a[", "a{") && !Juango.header_eq("ab", "abc")
end

import Mustache      # loads the Mustache extension (Juango.MustacheTemplates)

@testset "string_if_invalid, format_html, template engines" begin
    tr(s, ctx = Dict{String,Any}()) = render(Template(s), ctx)
    configure!(TEMPLATE_STRING_IF_INVALID = "INVALID(%s)")
    try
        @test tr("{{ missing.var }} {{ known }} {{ nope|upper }}", Dict("known" => "ok")) == "INVALID(missing.var) ok INVALID(nope)"
        @test tr("{% if missing %}yes{% else %}no{% endif %}") == "no"          # only output is affected
    finally
        configure!(TEMPLATE_STRING_IF_INVALID = "")
    end
    @test tr("[{{ missing }}]") == "[]"

    @test format_html("<a href=\"{}\">{}</a>", "/x?a=1&b=2", "<b>") == SafeString("<a href=\"/x?a=1&amp;b=2\">&lt;b&gt;</a>")
    @test format_html("{1}-{0} {name}", "a", mark_safe("<i>b</i>"); name = "<n>").s == "<i>b</i>-a &lt;n&gt;"
    @test format_html_join(", ", "<li>{}: {}</li>", [("a", 1), ("<b>", 2)]).s == "<li>a: 1</li>, <li>&lt;b&gt;: 2</li>"
    @test tr("{{ x }}", Dict("x" => format_html("<b>{}</b>", "&"))) == "<b>&amp;</b>"

    # a second engine: Mustache templates next to Juango's
    mdir = mktempdir()
    write(joinpath(mdir, "hello.mustache"), "Hi {{name}}! {{#items}}[{{.}}]{{/items}}")
    configure!(TEMPLATES = Any[Juango.JuangoTemplates(), Juango.MustacheTemplates(dirs = [mdir])])
    try
        @test render_to_string("hello.mustache", Dict("name" => "<Ann>", "items" => ["a", "b"])) == "Hi &lt;Ann&gt;! [a][b]"
        r = render(get(RequestFactory(), "/"), "hello.mustache", Dict("name" => "Bo", "items" => String[]))
        @test text(r) == "Hi Bo! " && r.templates == ["hello.mustache"]
        @test occursin("Hello", render_to_string("child.html", Dict("name" => "World")))     # Juango's engine still answers
        err = try get_template("nothing.mustache"); nothing catch e; e end
        @test err isa Juango.TemplateDoesNotExist && any(p -> startswith(p, mdir), err.tried)
    finally
        configure!(TEMPLATES = nothing)
    end

    # templates are cached; read again on change only with TEMPLATE_CACHE_CHECK_MTIME (default: with DEBUG)
    tdir = mktempdir()
    write(joinpath(tdir, "cached.html"), "one")
    old_debug = settings.DEBUG
    configure!(TEMPLATE_DIRS = vcat([tdir], settings.TEMPLATE_DIRS), TEMPLATE_CACHE_CHECK_MTIME = nothing, DEBUG = false)
    try
        @test render_to_string("cached.html") == "one"
        sleep(1.1); write(joinpath(tdir, "cached.html"), "two")
        @test render_to_string("cached.html") == "one"                          # production: read once
        configure!(DEBUG = true)
        @test render_to_string("cached.html") == "two"                          # development: reloaded
    finally
        configure!(TEMPLATE_DIRS = filter(!=(tdir), settings.TEMPLATE_DIRS), TEMPLATE_CACHE_CHECK_MTIME = true, DEBUG = old_debug)
    end
end

@testset "compiling templates in the background" begin
    override_settings(TEMPLATE_COMPILE = true) do
        @test Juango.COMPILE_TEMPLATES[] === :background
        t = Template("{% for x in xs %}{{ x|add:1 }},{% endfor %}{% if ok %}yes{% endif %}")
        ctx = Dict{String,Any}("xs" => [1, 2, 3], "ok" => true)
        @test render(t, ctx) == "2,3,4,yes"                     # interpreted, the first time: not compiled yet (#367)
        entry() = lock(() -> get(Juango.COMPILED_NODES, objectid(t.nodes), nothing), Juango.COMPILED_LOCK)
        @test entry() !== nothing && !entry().queued
        @test render(t, ctx) == "2,3,4,yes"                     # the second time: interpreted while the task compiles it
        @test entry().queued
        t0 = time()
        while (e = entry(); e === nothing || e.f === nothing) && time() - t0 < 60
            sleep(0.05)
        end
        @test entry().f isa Function
        @test render(t, ctx) == "2,3,4,yes"                     # now through the compiled function
    end
    override_settings(TEMPLATE_COMPILE = false) do
        @test Juango.COMPILE_TEMPLATES[] === :interpret
    end
    try
        @test_throws Juango.ImproperlyConfigured configure!(TEMPLATE_COMPILE = :sometimes)
    finally
        configure!(TEMPLATE_COMPILE = :eager)
    end
    @test Juango.COMPILE_TEMPLATES[] === :eager                 # the test setup's
end

@testset "numeric lookups on tuples (#127)" begin
    @test tr("{{ pair.0 }}|{{ pair.1 }}|{{ pair.5 }}|{% for x in pair.1 %}{{ x }}{% endfor %}", Dict("pair" => ([1], [2, 3]))) == "[1]|[2, 3]||23"
    @test tr("{{ nt.0 }}-{{ nt.b }}", Dict("nt" => (a = "x", b = "y"))) == "x-y"
    @test tr("{{ xs.2 }}", Dict("xs" => [1, 2])) == ""
end

@testset "a date's parts in templates (#155)" begin
    d = Date(2026, 11, 15)                                            # a Sunday
    @test tr("{{ d.year }}/{{ d.month }}/{{ d.day }} {{ d.weekday }} {{ d.isoweekday }}", Dict("d" => d)) == "2026/11/15 6 7"
    dt = DateTime(2026, 11, 15, 9, 5, 7, 250)
    @test tr("{{ t.hour }}:{{ t.minute }}:{{ t.second }} {{ t.microsecond }} {{ t.date }} {{ t.nope }}", Dict("t" => dt)) == "9:5:7 250000 Nov. 15, 2026 "      # (a date is localized: #271)
    @test tr("{{ t.hour }}h{{ t.minute }}", Dict("t" => Dates.Time(14, 30))) == "14h30"
    override_settings(USE_TZ = true, TIME_ZONE = "Pacific/Auckland") do      # UTC+13: shown, and taken apart, in local time
        z = Juango.TimeZones.ZonedDateTime(DateTime(2026, 11, 15, 12, 0), Juango.UTC_TZ)
        @test tr("{{ z.day }} {{ z.hour }}", Dict("z" => z)) == "16 1"
    end
    old = settings.ROOT_URLCONF
    try
        configure!(ROOT_URLCONF = vcat(old, [path("day/<int:y>/<int:m>/<int:d>/", req -> HttpResponse(""); name = "t155-day")]))
        @test tr("{% url 't155-day' d.year d.month d.day %}", Dict("d" => d)) == "/day/2026/11/15/"
    finally
        configure!(ROOT_URLCONF = old)
    end
end

@testset "checking templates (#166)" begin
    d = mktempdir()
    write(joinpath(d, "ok.html"), "{% load humanize %}{% for x in xs %}{{ x|upper|intcomma }}{% endfor %}{% url 'admin:index' %}")
    write(joinpath(d, "tag.html"), "{% iff x %}y{% endif %}")
    write(joinpath(d, "filter.html"), "{{ x|uppr }}")
    write(joinpath(d, "url.html"), "{% url 'no-such-view' %} {% url view_name_in_a_variable %}")
    write(joinpath(d, "inc.html"), "{% include 'nope/missing.html' %}{% include template_var %}")
    write(joinpath(d, "ext.html"), "{% extends 'missing-base.html' %}{% block a %}{% endblock %}")
    write(joinpath(d, "notes.bin"), "{% iff %}")                                           # not a template
    issues = Juango.template_issues(dirs = [d])
    byname = Dict(n => (id, m) for (id, n, m) in issues)
    @test !haskey(byname, "ok.html") && !haskey(byname, "notes.bin") && length(issues) == 5
    @test byname["tag.html"][1] == "templates.E101" && occursin("invalid block tag 'iff'", byname["tag.html"][2]) && occursin("did you mean 'if'?", byname["tag.html"][2])
    @test occursin("invalid filter: 'uppr'", byname["filter.html"][2]) && occursin("did you mean 'upper'?", byname["filter.html"][2])
    @test byname["url.html"] == ("templates.E102", "{% url 'no-such-view' %}: no URL pattern is named 'no-such-view'")
    @test byname["inc.html"][1] == "templates.E103" && occursin("nope/missing.html", byname["inc.html"][2])
    @test byname["ext.html"][1] == "templates.E103" && occursin("missing-base.html", byname["ext.html"][2])
    override_settings(TEMPLATE_DIRS = [d]) do
        @test count(m -> startswith(m.id, "templates.E10"), Juango.run_checks(tags = [:templates])) == 5
    end
end

@testset "components with parameters and slots (#166)" begin
    mkpath(joinpath(TPL, "components"))
    write(joinpath(TPL, "components", "card.html"),
          """{% props title size="md" %}<div class="card-{{ size }}"><h3>{{ title }}</h3>{% slot %}(empty){% endslot %}{% if slots.footer %}<footer>{% slot "footer" %}{% endslot %}</footer>{% endif %}{{ secret }}</div>""")
    write(joinpath(TPL, "components", "loose.html"), """[{{ a }}{{ b }}]""")
    write(joinpath(TPL, "components", "badge.html"), """<b>{{ text|upper }}</b>""")
    r(src, ctx = Dict{String,Any}()) = render(Template(src), ctx)
    page = """{% component "card" title=t %}Hi {{ who }}{% fill "footer" %}by {{ who }}{% endfill %}{% endcomponent %}"""
    @test r(page, Dict{String,Any}("t" => "Hello", "who" => "Ann", "secret" => "S")) ==
          """<div class="card-md"><h3>Hello</h3>Hi Ann<footer>by Ann</footer></div>"""      # slots see the page; the component doesn't
    @test r("""{% component "card" title="x" size="lg" %}{% endcomponent %}""") == """<div class="card-lg"><h3>x</h3>(empty)</div>"""
    @test r("""{% component "badge" text="new" / %}!""") == "<b>NEW</b>!"                  # self-closing; no props: any parameters
    @test r("""{% component "loose" a=1 b=2 / %}""") == "[12]"
    e = try r("""{% component "card" titel="x" / %}"""); nothing catch err; err end
    @test e isa Juango.TemplateSyntaxError && occursin("no parameter 'titel'; did you mean 'title'?", e.msg)
    e = try r("""{% component "card" / %}"""); nothing catch err; err end
    @test occursin("needs the parameter 'title'", e.msg)
    e = try r("""{% component "crad" title="x" / %}"""); nothing catch err; err end
    @test occursin("no component 'crad'", e.msg) && occursin("did you mean 'card'?", e.msg)
    @test_throws Juango.TemplateSyntaxError Template("""{% component "card" %}{% fill "a" %}1{% endfill %}{% fill "a" %}2{% endfill %}{% endcomponent %}""")
    # declared in Julia, with code computing extra context
    component!("greeting"; template = "components/badge.html", params = [:name, :loud => false],
               context = (p, req) -> Dict("text" => (p["loud"] ? "hello, " : "hi, ") * string(p["name"])))      # (template literals are SafeStrings)
    @test r("""{% component "greeting" name="bo" loud=true / %}""") == "<b>HELLO, BO</b>"
    @test r("""{% component "greeting" name="bo" / %}""") == "<b>HI, BO</b>"
    @test occursin("no parameter 'nme'", (try r("""{% component "greeting" nme="x" / %}""") catch err; err end).msg)
    # the template check knows components
    d = mktempdir()
    write(joinpath(d, "uses.html"), """{% component "nosuchcomp" / %}{% component "card" title="ok" / %}""")
    @test [(i, m) for (i, _, m) in Juango.template_issues(dirs = [d])] |> only |> first == "templates.E104"
    delete!(Juango.COMPONENTS, "greeting")
end

@testset "templates: sanitize_html (bleach / nh3) (#317)" begin
    s(x; kw...) = string(sanitize_html(x; kw...))
    @test sanitize_html("<b>x</b>") isa SafeString
    # disallowed tags taken out with their text kept; script and style with their content
    @test s("<p>Hi <b>there</b> <script>alert(1)</script><blink>x</blink></p>") == "<p>Hi <b>there</b> x</p>"
    @test s("<style>p{}</style><SCRIPT>a<b>c</b></SCRIPT>after") == "after"
    @test s("<<script>script>alert(1)<</script>/script>") == "&lt;/script&gt;"
    @test s("<object><param name=x></object>ok"; clean_content_tags = ["object"]) == "ok"
    # attributes: allowed per tag and for every tag; event handlers gone; the first of a repeated one wins
    @test s("<p onmouseover=x title=\"a\" title=\"b\" class=c>dup</p>") == "<p title=\"a\">dup</p>"
    @test s("<img src=x onerror=alert(1) alt='a\"b'>") == "<img src=\"x\" alt=\"a&quot;b\">"
    # URLs: only allowed schemes, relative ones kept, control characters in a scheme don't hide it
    @test s("<a href=\"javascript:alert(1)\">a</a>") == "<a rel=\"noopener noreferrer\">a</a>"
    @test s("<a href=\"java\tscript:x\">b</a><a href=\" JaVaScRiPt:x\">c</a><a href=\"&#106;avascript:x\">d</a>") ==
          "<a rel=\"noopener noreferrer\">b</a><a rel=\"noopener noreferrer\">c</a><a rel=\"noopener noreferrer\">d</a>"
    @test s("<a href='/rel?x=1:2#y'>c</a>") == "<a href=\"/rel?x=1:2#y\" rel=\"noopener noreferrer\">c</a>"
    @test s("<img src=\"data:image/png;base64,AA\">") == "<img>"
    @test s("<img src=\"data:image/png;base64,AA\">"; protocols = ["data"]) == "<img src=\"data:image/png;base64,AA\">"
    @test s("<a href=\"HTTPS://e.com\" rel=\"me\">d</a>") == "<a href=\"HTTPS://e.com\" rel=\"noopener noreferrer\">d</a>"
    @test s("<a href=x rel=me>z</a>"; link_rel = nothing, attributes = Dict("a" => ["href", "rel"])) == "<a href=\"x\" rel=\"me\">z</a>"
    @test s("<img srcset=\"a.png 1x, javascript:x 2x\">"; attributes = Dict("img" => ["srcset"])) == "<img>"
    @test s("<img srcset=\"a.png 1x, /b.png 2x\">"; attributes = Dict("img" => ["srcset"])) == "<img srcset=\"a.png 1x, /b.png 2x\">"
    # style: only allowed CSS properties, and nothing that loads anything
    st = (attributes = Dict("p" => ["style"]), css_properties = ["color", "background"])
    @test s("<p style=\"color: red; background: url(x); position:fixed\">s</p>"; st...) == "<p style=\"color: red\">s</p>"
    @test s("<p style=\"background: expression(alert(1))\">s</p>"; st...) == "<p>s</p>"
    @test s("<p style=\"color: red\">s</p>"; attributes = Dict("p" => ["style"])) == "<p>s</p>"       # (no css_properties: none)
    # attribute_filter
    @test s("<a href=x title=y>z</a>"; link_rel = nothing, attribute_filter = (t, n, v) -> n == "title" ? uppercase(v) : v) ==
          "<a href=\"x\" title=\"Y\">z</a>"
    @test s("<a href=x title=y>z</a>"; link_rel = nothing, attribute_filter = (t, n, v) -> n == "href" ? nothing : v) ==
          "<a title=\"y\">z</a>"
    # well formed: open tags closed, stray end tags dropped, implied end tags as a browser's
    @test s("<div><p>unclosed <em>em</div></b></i> tail") == "<div><p>unclosed <em>em</em></p></div> tail"
    @test s("<ul><li>a<li>b<ul><li>c<li>d</ul></ul>") == "<ul><li>a</li><li>b<ul><li>c</li><li>d</li></ul></li></ul>"
    @test s("<p>one<p>two<div>three</div>") == "<p>one</p><p>two</p><div>three</div>"
    @test s("<table><tr><td>a<td>b<tr><td>c</table>") == "<table><tr><td>a</td><td>b</td></tr><tr><td>c</td></tr></table>"
    @test s("<b/>x<br/><img src=a.png />") == "<b></b>x<br><img src=\"a.png\">"
    # text escaped, references decoded and written again; comments, CDATA and processing instructions gone
    @test s("&lt;script&gt; &amp; <b>a &amp; b</b> &unknown; <!-- c --><![CDATA[x]]><?pi?>") ==
          "&lt;script&gt; &amp; <b>a &amp; b</b> &amp;unknown; "
    @test s("<textarea><b>x</textarea>") == "&lt;b&gt;x"
    @test s("<b>a</b>"; tags = ["i"]) == "a"
    # the filter
    @test render(Template("{{ x|sanitize }}"), Dict("x" => "<b>ok</b><script>bad()</script><i onclick=x>i</i>")) == "<b>ok</b><i>i</i>"
end

@testset "templates: review fixes (#369, #370, #373)" begin
    # (#373) yesno with fewer than two options: the value
    for v in (false, nothing)
        @test tr("{{ f|yesno:\"on\" }}", Dict("f" => v)) == tr("{{ f }}", Dict("f" => v))
    end
    # (#370) a Rational or Irrational shows as a number
    @test tr("{{ r }}", Dict("r" => 1 // 4)) == "0.25" && startswith(tr("{{ p }}", Dict("p" => π)), "3.14")
    # (#369) a value's own %% stays as it is in blocktranslate
    @test tr("{% load i18n %}{% blocktranslate %}Note: {{ text }}{% endblocktranslate %}", Dict("text" => "50%% off")) == "Note: 50%% off"
end

@testset "allocation fast paths give the same results (#406)" begin
    tr(s, ctx = Dict{String,Any}()) = render(Template(s), ctx)
    # datetimes read as text: the regex-free parser, and the other forms after it
    p = Juango.plain_db_datetime
    @test p("2025-01-02T03:04:05") == DateTime(2025, 1, 2, 3, 4, 5) && p("2025-01-02 03:04") == DateTime(2025, 1, 2, 3, 4)
    @test p("2025-01-02 03:04:05.5") == DateTime(2025, 1, 2, 3, 4, 5, 500) && p("2025-01-02 03:04:05.123456") == DateTime(2025, 1, 2, 3, 4, 5, 123)
    @test p("2025-13-02 03:04:05") === nothing && p("2025-02-30 00:00:00") === nothing && p("2025-01-02 03:04:05+01:00") === nothing
    @test p("2025-01-02") === nothing && p("2025-01-02 3:04:05") === nothing && p("2025-01-02 03:04:05.") === nothing
    for s in ("2025-01-02T03:04:05", "2025-01-02 03:04:05.25", "2025-01-02 03:04", "2025-01-02 3:04:05", "2025-01-02",
              "2010-10-12 15:29:22.063202", "2025-01-02T03:04:05Z", "2025-01-02 03:04:05+05:30")
        old = something(Juango.parse_aware_datetime(s), Juango.todatetime(s), Juango.parse_db_datetime(s), s)
        @test Juango.db_datetime_value(s) == old
    end
    # numbers: grouping from the right, the decimal part kept, a negative sign before the groups
    @test Juango.number_format(1234567; grouping = true) == "1,234,567" && Juango.number_format(-1234.5; grouping = true) == "-1,234.5"
    @test Juango.number_format(123; grouping = true) == "123" && Juango.number_format(-12; grouping = false) == "-12"
    @test Juango.number_format(1234.5678; decimals = 2, grouping = true) == "1,234.57" && Juango.number_format(0.5) == "0.5"
    @test tr("{{ n }} {{ m }}", Dict("n" => 1234, "m" => -7)) == "1234 -7"
    # strings built in a reused buffer stay as they were when the buffer is used again; a nested use gets its own
    a = Juango.number_format(1234567; grouping = true); b = Juango.number_format(7654321.25; grouping = true)
    @test a == "1,234,567" && b == "7,654,321.25"
    @test Juango.format_date(DateTime(2026, 1, 2, 3, 4, 5), "c") == "2026-01-02T03:04:05" &&
          Juango.format_date(DateTime(2026, 1, 2, 3, 4, 5, 250), "j c") == "2 2026-01-02T03:04:05.250000"
    big = Juango.join_filter(fill("x", 50_000), ",", false)
    @test length(big.s) == 99_999 && Juango.join_filter(["a", "b"], "-", false).s == "a-b"
    @test Juango.is_format_name("DATE_FORMAT") && !Juango.is_format_name("Date_FORMAT") && !Juango.is_format_name("ABC")
    @test Juango.lang_base("pt-BR") == "pt" && Juango.lang_base("zh_Hant") == "zh" && Juango.lang_base(:en) == "en"
    # URL paths: the /s kept, the rest quoted as each segment is
    @test Juango.quote_url_path("/a b/ü/x~y/") == "/a%20b/%C3%BC/x~y/" && Juango.quote_url_path("/plain/") == "/plain/"
    @test Juango.path_quote("a/b") == "a%2Fb"
    @test Juango.Admin.has_dunder(:author__name) && !Juango.Admin.has_dunder(:author_name) && !Juango.Admin.has_dunder(:_x)
    @test Juango.Admin.admin_quote("a/b_c") == "a_2Fb_5Fc" && Juango.Admin.admin_quote("plain") == "plain"
    # title: Python's, ASCII or not
    @test tr("{{ s|title }}", Dict("s" => "hello wORLD 3rd o'neil")) == "Hello World 3rd O&#x27;Neil"
    @test tr("{{ s|title }}", Dict("s" => "élan vital")) == "Élan Vital"
    @test tr("{{ xs|join:\", \" }}", Dict("xs" => ["a", "<b>", Juango.SafeString("<i>")])) == "a, &lt;b&gt;, <i>"
    # NamedTuple fields, and a missing one
    @test tr("{{ t.a }}{{ t.b }}[{{ t.c }}]", Dict("t" => (a = 1, b = "x<"))) == "1x&lt;[]"
    # cycles keep their own counters, and resetcycle still resets them
    @test tr("{% for i in xs %}{% cycle 'a' 'b' %}{% cycle 'x' 'y' 'z' %}{% endfor %}", Dict("xs" => 1:4)) == "axbyazbx"
    @test tr("{% for i in xs %}{% cycle 'a' 'b' as c %}{% if i == 2 %}{% resetcycle c %}{% endif %}{% endfor %}", Dict("xs" => 1:4)) == "abab"
    # a loop's scope is reused for the next loop, and nothing of the last one is left in it
    @test tr("{% for i in xs %}{{ i }}{% endfor %}|{% for j in ys %}{{ i }}{{ j }}{% endfor %}", Dict("xs" => 1:2, "ys" => 3:4)) == "12|34"
    @test tr("{% for r in rows %}{% for c in r %}{{ forloop.parentloop.counter }}{{ c }}{% endfor %}{% endfor %}",
             Dict("rows" => [[1, 2], [3]])) == "111223"
end

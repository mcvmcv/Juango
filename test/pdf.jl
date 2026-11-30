@testset "html_to_pdf and PDFResponse: printable pages through an installed renderer (#112)" begin
    # the @page rule and <base> go at the start of the head
    @test Juango.pdf_page_html("<p>x</p>") == "<p>x</p>"
    @test Juango.pdf_page_html("<html><head><title>t</title></head><body>x</body></html>"; page_size = "A4", landscape = true) ==
          "<html><head><style>@page { size: A4 landscape }</style><title>t</title></head><body>x</body></html>"
    @test Juango.pdf_page_html("<html lang=\"en\"><body>x</body></html>"; margin = "1cm") ==
          "<html lang=\"en\"><head><style>@page { margin: 1cm }</style></head><body>x</body></html>"
    @test Juango.pdf_page_html("<p>x</p>"; landscape = true, base_url = "https://example.com/") ==
          "<base href=\"https://example.com/\"><style>@page { size: landscape }</style><p>x</p>"
    @test Juango.pdf_page_html("<HEAD class=\"a\">ü</HEAD>"; page_size = "62mm 29mm") ==
          "<HEAD class=\"a\"><style>@page { size: 62mm 29mm }</style>ü</HEAD>"
    # wkhtmltopdf reads options rather than @page
    @test Juango.wkhtmltopdf_args("A4", true, "5mm") == ["--page-size", "A4", "--orientation", "Landscape", "-T", "5mm", "-B", "5mm", "-L", "5mm", "-R", "5mm"]
    @test Juango.wkhtmltopdf_args("62mm 29mm", false, nothing) == ["--page-width", "62mm", "--page-height", "29mm"]
    @test Juango.pdf_engine_of("/opt/bin/wkhtmltopdf") === :wkhtmltopdf && Juango.pdf_engine_of("google-chrome") === :chromium
    @test_throws PDFError Juango.pdf_engine_of("/usr/bin/printer")
    @test_throws PDFError html_to_pdf("<p>x</p>"; engine = :prince)
    @test_throws ArgumentError html_to_pdf("<p>x</p>"; engine = 3)

    # a function as the engine: the template is rendered with the request, then handed over
    seen = Ref("")
    fake = html -> (seen[] = html; Vector{UInt8}("%PDF-1.4 fake"))
    req = get(RequestFactory(), "/label/")
    r = PDFResponse(req, Template("<html><head></head><body>Plate {{ name }}</body></html>"), Dict("name" => "P1 & co");
                    engine = fake, filename = "plate 1.pdf", page_size = "62mm 29mm")
    @test r.status == 200 && Juango.getheader(r, "Content-Type") == "application/pdf"
    @test String(r.body) == "%PDF-1.4 fake"
    @test occursin("inline", Juango.getheader(r, "Content-Disposition")) && occursin("plate 1.pdf", Juango.getheader(r, "Content-Disposition"))
    @test occursin("Plate P1 &amp; co", seen[]) && occursin("@page { size: 62mm 29mm }", seen[])
    r = PDFResponse(Vector{UInt8}("%PDF"); filename = "r.pdf", as_attachment = true)
    @test startswith(Juango.getheader(r, "Content-Disposition"), "attachment")
    @test_throws PDFError html_to_pdf("<p>x</p>"; engine = html -> "not bytes")
    override_settings(PDF_ENGINE = fake) do                           # (the setting picks the engine)
        @test String(html_to_pdf("<p>s</p>")) == "%PDF-1.4 fake" && seen[] == "<p>s</p>"
    end

    # an installed renderer: a stand-in weasyprint (its arguments are --quiet in.html out.pdf)
    if Sys.isunix()
        mktempdir() do dir
            ok = joinpath(dir, "weasyprint")
            write(ok, "#!/bin/sh\nprintf '%%PDF-from ' > \"\$3\"; cat \"\$2\" >> \"\$3\"\n"); chmod(ok, 0o755)
            pdf = html_to_pdf("<p>hi</p>"; engine = ok)
            @test String(pdf) == "%PDF-from <p>hi</p>"
            @test String(html_to_pdf("<p>b</p>"; engine = :weasyprint => ok)) == "%PDF-from <p>b</p>"
            bad = joinpath(dir, "bad", "weasyprint"); mkpath(dirname(bad))
            write(bad, "#!/bin/sh\necho 'boom: no fonts' >&2\nexit 3\n"); chmod(bad, 0o755)
            e = try html_to_pdf("<p>x</p>"; engine = bad); nothing catch err; err end
            @test e isa PDFError && occursin("exit 3", e.msg) && occursin("boom: no fonts", e.msg)
            slow = joinpath(dir, "slow", "weasyprint"); mkpath(dirname(slow))
            write(slow, "#!/bin/sh\nexec sleep 30\n"); chmod(slow, 0o755)
            t = @elapsed (e = try html_to_pdf("<p>x</p>"; engine = slow, timeout = 1); nothing catch err; err end)
            @test e isa PDFError && occursin("longer than 1s", e.msg) && t < 15
            empty = joinpath(dir, "empty", "weasyprint"); mkpath(dirname(empty))
            write(empty, "#!/bin/sh\nexit 0\n"); chmod(empty, 0o755)
            @test_throws PDFError html_to_pdf("<p>x</p>"; engine = empty)
        end
    end

    # a real headless Chromium (opt-in, as the browser tests: JUANGO_BROWSER_TESTS=1)
    if get(ENV, "JUANGO_BROWSER_TESTS", "") == "1" && Sys.which("chromium") !== nothing
        pdf = html_to_pdf("<html><body><h1>Plate P1</h1></body></html>"; engine = :chromium, page_size = "62mm 29mm")
        @test length(pdf) > 500 && String(pdf[1:5]) == "%PDF-"
    end
end

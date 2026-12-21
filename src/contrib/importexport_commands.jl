# django-import-export's commands (#568): export and import (contrib/importexport.jl) ---------------------------
# (here, after core/command_args.jl, which they need)
#
#     export csv shop.Sample > samples.csv        # or a resource the admin has for the model
#     import shop.Sample samples.csv --noinput [--dry-run] [--format csv] [--raise-errors]

"Resources the `import` and `export` commands know by name (`register_resource!`), besides `app.Model`."
const NAMED_RESOURCES = Dict{String,Any}()
"`register_resource!(name, resource)`: the `import` and `export` commands take `name` for the resource."
register_resource!(name::AbstractString, r::AnyResource) = (NAMED_RESOURCES[String(name)] = r; r)

"A command's resource: one registered by name, else `app.Model`'s (the admin's, when it has one, else every field)."
function command_resource(name::AbstractString)
    haskey(NAMED_RESOURCES, name) && return NAMED_RESOURCES[name]
    app, _, mname = rpartition(name, '.')
    T = nothing
    isempty(app) || for M in MODEL_LIST
        m = modelmeta(M)
        (m.app == app && lowercase(m.name) == lowercase(mname)) && (T = M; break)
    end
    T === nothing && throw(CommandError("Cannot import '$name' as a resource class or model."))
    r = admin_resource(T)
    r isa ModelResource ? r : ModelResource(T)
end
"The admin site's import/export resource of a model (its first), or nothing."
function admin_resource(@nospecialize(T))
    isdefined(@__MODULE__, :Admin) || return nothing
    A = getfield(@__MODULE__, :Admin)
    A.is_registered(T) || return nothing
    rs = A.import_export_resources(A.site.registry[A.admin_key(T)])
    isempty(rs) ? nothing : rs[1]
end

function command_format(name, file)
    if name !== nothing
        f = format_symbol(name)
        f in ALL_EXPORT_FORMATS || throw(CommandError("Cannot import '$name' format class."))
        return f
    end
    f = file === nothing ? nothing : format_of(file)
    f === nothing && throw(CommandError("Cannot determine MIME type for '$file'.  Please specify format with --format."))
    f
end

# --- the commands' --encoding: Python's codecs the commands' files are likely to be in, without a dependency ---

"Single-byte encodings: the characters of bytes 0x80-0xff (U+FFFD: a byte the encoding leaves undefined)."
const SINGLE_BYTE_CODECS = Dict{String,String}(
    "cp1250" => "\u20ac\ufffd\u201a\ufffd\u201e\u2026\u2020\u2021\ufffd\u2030\u0160\u2039\u015a\u0164\u017d\u0179\ufffd\u2018\u2019\u201c\u201d\u2022\u2013\u2014\ufffd\u2122\u0161\u203a\u015b\u0165\u017e\u017a\u00a0\u02c7\u02d8\u0141\u00a4\u0104\u00a6\u00a7\u00a8\u00a9\u015e\u00ab\u00ac\u00ad\u00ae\u017b\u00b0\u00b1\u02db\u0142\u00b4\u00b5\u00b6\u00b7\u00b8\u0105\u015f\u00bb\u013d\u02dd\u013e\u017c\u0154\u00c1\u00c2\u0102\u00c4\u0139\u0106\u00c7\u010c\u00c9\u0118\u00cb\u011a\u00cd\u00ce\u010e\u0110\u0143\u0147\u00d3\u00d4\u0150\u00d6\u00d7\u0158\u016e\u00da\u0170\u00dc\u00dd\u0162\u00df\u0155\u00e1\u00e2\u0103\u00e4\u013a\u0107\u00e7\u010d\u00e9\u0119\u00eb\u011b\u00ed\u00ee\u010f\u0111\u0144\u0148\u00f3\u00f4\u0151\u00f6\u00f7\u0159\u016f\u00fa\u0171\u00fc\u00fd\u0163\u02d9",
    "cp1251" => "\u0402\u0403\u201a\u0453\u201e\u2026\u2020\u2021\u20ac\u2030\u0409\u2039\u040a\u040c\u040b\u040f\u0452\u2018\u2019\u201c\u201d\u2022\u2013\u2014\ufffd\u2122\u0459\u203a\u045a\u045c\u045b\u045f\u00a0\u040e\u045e\u0408\u00a4\u0490\u00a6\u00a7\u0401\u00a9\u0404\u00ab\u00ac\u00ad\u00ae\u0407\u00b0\u00b1\u0406\u0456\u0491\u00b5\u00b6\u00b7\u0451\u2116\u0454\u00bb\u0458\u0405\u0455\u0457\u0410\u0411\u0412\u0413\u0414\u0415\u0416\u0417\u0418\u0419\u041a\u041b\u041c\u041d\u041e\u041f\u0420\u0421\u0422\u0423\u0424\u0425\u0426\u0427\u0428\u0429\u042a\u042b\u042c\u042d\u042e\u042f\u0430\u0431\u0432\u0433\u0434\u0435\u0436\u0437\u0438\u0439\u043a\u043b\u043c\u043d\u043e\u043f\u0440\u0441\u0442\u0443\u0444\u0445\u0446\u0447\u0448\u0449\u044a\u044b\u044c\u044d\u044e\u044f",
    "cp1252" => "\u20ac\ufffd\u201a\u0192\u201e\u2026\u2020\u2021\u02c6\u2030\u0160\u2039\u0152\ufffd\u017d\ufffd\ufffd\u2018\u2019\u201c\u201d\u2022\u2013\u2014\u02dc\u2122\u0161\u203a\u0153\ufffd\u017e\u0178\u00a0\u00a1\u00a2\u00a3\u00a4\u00a5\u00a6\u00a7\u00a8\u00a9\u00aa\u00ab\u00ac\u00ad\u00ae\u00af\u00b0\u00b1\u00b2\u00b3\u00b4\u00b5\u00b6\u00b7\u00b8\u00b9\u00ba\u00bb\u00bc\u00bd\u00be\u00bf\u00c0\u00c1\u00c2\u00c3\u00c4\u00c5\u00c6\u00c7\u00c8\u00c9\u00ca\u00cb\u00cc\u00cd\u00ce\u00cf\u00d0\u00d1\u00d2\u00d3\u00d4\u00d5\u00d6\u00d7\u00d8\u00d9\u00da\u00db\u00dc\u00dd\u00de\u00df\u00e0\u00e1\u00e2\u00e3\u00e4\u00e5\u00e6\u00e7\u00e8\u00e9\u00ea\u00eb\u00ec\u00ed\u00ee\u00ef\u00f0\u00f1\u00f2\u00f3\u00f4\u00f5\u00f6\u00f7\u00f8\u00f9\u00fa\u00fb\u00fc\u00fd\u00fe\u00ff",
    "cp1253" => "\u20ac\ufffd\u201a\u0192\u201e\u2026\u2020\u2021\ufffd\u2030\ufffd\u2039\ufffd\ufffd\ufffd\ufffd\ufffd\u2018\u2019\u201c\u201d\u2022\u2013\u2014\ufffd\u2122\ufffd\u203a\ufffd\ufffd\ufffd\ufffd\u00a0\u0385\u0386\u00a3\u00a4\u00a5\u00a6\u00a7\u00a8\u00a9\ufffd\u00ab\u00ac\u00ad\u00ae\u2015\u00b0\u00b1\u00b2\u00b3\u0384\u00b5\u00b6\u00b7\u0388\u0389\u038a\u00bb\u038c\u00bd\u038e\u038f\u0390\u0391\u0392\u0393\u0394\u0395\u0396\u0397\u0398\u0399\u039a\u039b\u039c\u039d\u039e\u039f\u03a0\u03a1\ufffd\u03a3\u03a4\u03a5\u03a6\u03a7\u03a8\u03a9\u03aa\u03ab\u03ac\u03ad\u03ae\u03af\u03b0\u03b1\u03b2\u03b3\u03b4\u03b5\u03b6\u03b7\u03b8\u03b9\u03ba\u03bb\u03bc\u03bd\u03be\u03bf\u03c0\u03c1\u03c2\u03c3\u03c4\u03c5\u03c6\u03c7\u03c8\u03c9\u03ca\u03cb\u03cc\u03cd\u03ce\ufffd",
    "cp1254" => "\u20ac\ufffd\u201a\u0192\u201e\u2026\u2020\u2021\u02c6\u2030\u0160\u2039\u0152\ufffd\ufffd\ufffd\ufffd\u2018\u2019\u201c\u201d\u2022\u2013\u2014\u02dc\u2122\u0161\u203a\u0153\ufffd\ufffd\u0178\u00a0\u00a1\u00a2\u00a3\u00a4\u00a5\u00a6\u00a7\u00a8\u00a9\u00aa\u00ab\u00ac\u00ad\u00ae\u00af\u00b0\u00b1\u00b2\u00b3\u00b4\u00b5\u00b6\u00b7\u00b8\u00b9\u00ba\u00bb\u00bc\u00bd\u00be\u00bf\u00c0\u00c1\u00c2\u00c3\u00c4\u00c5\u00c6\u00c7\u00c8\u00c9\u00ca\u00cb\u00cc\u00cd\u00ce\u00cf\u011e\u00d1\u00d2\u00d3\u00d4\u00d5\u00d6\u00d7\u00d8\u00d9\u00da\u00db\u00dc\u0130\u015e\u00df\u00e0\u00e1\u00e2\u00e3\u00e4\u00e5\u00e6\u00e7\u00e8\u00e9\u00ea\u00eb\u00ec\u00ed\u00ee\u00ef\u011f\u00f1\u00f2\u00f3\u00f4\u00f5\u00f6\u00f7\u00f8\u00f9\u00fa\u00fb\u00fc\u0131\u015f\u00ff",
    "cp1257" => "\u20ac\ufffd\u201a\ufffd\u201e\u2026\u2020\u2021\ufffd\u2030\ufffd\u2039\ufffd\u00a8\u02c7\u00b8\ufffd\u2018\u2019\u201c\u201d\u2022\u2013\u2014\ufffd\u2122\ufffd\u203a\ufffd\u00af\u02db\ufffd\u00a0\ufffd\u00a2\u00a3\u00a4\ufffd\u00a6\u00a7\u00d8\u00a9\u0156\u00ab\u00ac\u00ad\u00ae\u00c6\u00b0\u00b1\u00b2\u00b3\u00b4\u00b5\u00b6\u00b7\u00f8\u00b9\u0157\u00bb\u00bc\u00bd\u00be\u00e6\u0104\u012e\u0100\u0106\u00c4\u00c5\u0118\u0112\u010c\u00c9\u0179\u0116\u0122\u0136\u012a\u013b\u0160\u0143\u0145\u00d3\u014c\u00d5\u00d6\u00d7\u0172\u0141\u015a\u016a\u00dc\u017b\u017d\u00df\u0105\u012f\u0101\u0107\u00e4\u00e5\u0119\u0113\u010d\u00e9\u017a\u0117\u0123\u0137\u012b\u013c\u0161\u0144\u0146\u00f3\u014d\u00f5\u00f6\u00f7\u0173\u0142\u015b\u016b\u00fc\u017c\u017e\u02d9",
    "iso88592" => "\u0080\u0081\u0082\u0083\u0084\u0085\u0086\u0087\u0088\u0089\u008a\u008b\u008c\u008d\u008e\u008f\u0090\u0091\u0092\u0093\u0094\u0095\u0096\u0097\u0098\u0099\u009a\u009b\u009c\u009d\u009e\u009f\u00a0\u0104\u02d8\u0141\u00a4\u013d\u015a\u00a7\u00a8\u0160\u015e\u0164\u0179\u00ad\u017d\u017b\u00b0\u0105\u02db\u0142\u00b4\u013e\u015b\u02c7\u00b8\u0161\u015f\u0165\u017a\u02dd\u017e\u017c\u0154\u00c1\u00c2\u0102\u00c4\u0139\u0106\u00c7\u010c\u00c9\u0118\u00cb\u011a\u00cd\u00ce\u010e\u0110\u0143\u0147\u00d3\u00d4\u0150\u00d6\u00d7\u0158\u016e\u00da\u0170\u00dc\u00dd\u0162\u00df\u0155\u00e1\u00e2\u0103\u00e4\u013a\u0107\u00e7\u010d\u00e9\u0119\u00eb\u011b\u00ed\u00ee\u010f\u0111\u0144\u0148\u00f3\u00f4\u0151\u00f6\u00f7\u0159\u016f\u00fa\u0171\u00fc\u00fd\u0163\u02d9",
    "iso885915" => "\u0080\u0081\u0082\u0083\u0084\u0085\u0086\u0087\u0088\u0089\u008a\u008b\u008c\u008d\u008e\u008f\u0090\u0091\u0092\u0093\u0094\u0095\u0096\u0097\u0098\u0099\u009a\u009b\u009c\u009d\u009e\u009f\u00a0\u00a1\u00a2\u00a3\u20ac\u00a5\u0160\u00a7\u0161\u00a9\u00aa\u00ab\u00ac\u00ad\u00ae\u00af\u00b0\u00b1\u00b2\u00b3\u017d\u00b5\u00b6\u00b7\u017e\u00b9\u00ba\u00bb\u0152\u0153\u0178\u00bf\u00c0\u00c1\u00c2\u00c3\u00c4\u00c5\u00c6\u00c7\u00c8\u00c9\u00ca\u00cb\u00cc\u00cd\u00ce\u00cf\u00d0\u00d1\u00d2\u00d3\u00d4\u00d5\u00d6\u00d7\u00d8\u00d9\u00da\u00db\u00dc\u00dd\u00de\u00df\u00e0\u00e1\u00e2\u00e3\u00e4\u00e5\u00e6\u00e7\u00e8\u00e9\u00ea\u00eb\u00ec\u00ed\u00ee\u00ef\u00f0\u00f1\u00f2\u00f3\u00f4\u00f5\u00f6\u00f7\u00f8\u00f9\u00fa\u00fb\u00fc\u00fd\u00fe\u00ff",
    "koi8r" => "\u2500\u2502\u250c\u2510\u2514\u2518\u251c\u2524\u252c\u2534\u253c\u2580\u2584\u2588\u258c\u2590\u2591\u2592\u2593\u2320\u25a0\u2219\u221a\u2248\u2264\u2265\u00a0\u2321\u00b0\u00b2\u00b7\u00f7\u2550\u2551\u2552\u0451\u2553\u2554\u2555\u2556\u2557\u2558\u2559\u255a\u255b\u255c\u255d\u255e\u255f\u2560\u2561\u0401\u2562\u2563\u2564\u2565\u2566\u2567\u2568\u2569\u256a\u256b\u256c\u00a9\u044e\u0430\u0431\u0446\u0434\u0435\u0444\u0433\u0445\u0438\u0439\u043a\u043b\u043c\u043d\u043e\u043f\u044f\u0440\u0441\u0442\u0443\u0436\u0432\u044c\u044b\u0437\u0448\u044d\u0449\u0447\u044a\u042e\u0410\u0411\u0426\u0414\u0415\u0424\u0413\u0425\u0418\u0419\u041a\u041b\u041c\u041d\u041e\u041f\u042f\u0420\u0421\u0422\u0423\u0416\u0412\u042c\u042b\u0417\u0428\u042d\u0429\u0427\u042a",
    "macroman" => "\u00c4\u00c5\u00c7\u00c9\u00d1\u00d6\u00dc\u00e1\u00e0\u00e2\u00e4\u00e3\u00e5\u00e7\u00e9\u00e8\u00ea\u00eb\u00ed\u00ec\u00ee\u00ef\u00f1\u00f3\u00f2\u00f4\u00f6\u00f5\u00fa\u00f9\u00fb\u00fc\u2020\u00b0\u00a2\u00a3\u00a7\u2022\u00b6\u00df\u00ae\u00a9\u2122\u00b4\u00a8\u2260\u00c6\u00d8\u221e\u00b1\u2264\u2265\u00a5\u00b5\u2202\u2211\u220f\u03c0\u222b\u00aa\u00ba\u03a9\u00e6\u00f8\u00bf\u00a1\u00ac\u221a\u0192\u2248\u2206\u00ab\u00bb\u2026\u00a0\u00c0\u00c3\u00d5\u0152\u0153\u2013\u2014\u201c\u201d\u2018\u2019\u00f7\u25ca\u00ff\u0178\u2044\u20ac\u2039\u203a\ufb01\ufb02\u2021\u00b7\u201a\u201e\u2030\u00c2\u00ca\u00c1\u00cb\u00c8\u00cd\u00ce\u00cf\u00cc\u00d3\u00d4\uf8ff\u00d2\u00da\u00db\u00d9\u0131\u02c6\u02dc\u00af\u02d8\u02d9\u02da\u00b8\u02dd\u02db\u02c7",
    "cp437" => "\u00c7\u00fc\u00e9\u00e2\u00e4\u00e0\u00e5\u00e7\u00ea\u00eb\u00e8\u00ef\u00ee\u00ec\u00c4\u00c5\u00c9\u00e6\u00c6\u00f4\u00f6\u00f2\u00fb\u00f9\u00ff\u00d6\u00dc\u00a2\u00a3\u00a5\u20a7\u0192\u00e1\u00ed\u00f3\u00fa\u00f1\u00d1\u00aa\u00ba\u00bf\u2310\u00ac\u00bd\u00bc\u00a1\u00ab\u00bb\u2591\u2592\u2593\u2502\u2524\u2561\u2562\u2556\u2555\u2563\u2551\u2557\u255d\u255c\u255b\u2510\u2514\u2534\u252c\u251c\u2500\u253c\u255e\u255f\u255a\u2554\u2569\u2566\u2560\u2550\u256c\u2567\u2568\u2564\u2565\u2559\u2558\u2552\u2553\u256b\u256a\u2518\u250c\u2588\u2584\u258c\u2590\u2580\u03b1\u00df\u0393\u03c0\u03a3\u03c3\u00b5\u03c4\u03a6\u0398\u03a9\u03b4\u221e\u03c6\u03b5\u2229\u2261\u00b1\u2265\u2264\u2320\u2321\u00f7\u2248\u00b0\u2219\u00b7\u221a\u207f\u00b2\u25a0\u00a0",
    "cp850" => "\u00c7\u00fc\u00e9\u00e2\u00e4\u00e0\u00e5\u00e7\u00ea\u00eb\u00e8\u00ef\u00ee\u00ec\u00c4\u00c5\u00c9\u00e6\u00c6\u00f4\u00f6\u00f2\u00fb\u00f9\u00ff\u00d6\u00dc\u00f8\u00a3\u00d8\u00d7\u0192\u00e1\u00ed\u00f3\u00fa\u00f1\u00d1\u00aa\u00ba\u00bf\u00ae\u00ac\u00bd\u00bc\u00a1\u00ab\u00bb\u2591\u2592\u2593\u2502\u2524\u00c1\u00c2\u00c0\u00a9\u2563\u2551\u2557\u255d\u00a2\u00a5\u2510\u2514\u2534\u252c\u251c\u2500\u253c\u00e3\u00c3\u255a\u2554\u2569\u2566\u2560\u2550\u256c\u00a4\u00f0\u00d0\u00ca\u00cb\u00c8\u0131\u00cd\u00ce\u00cf\u2518\u250c\u2588\u2584\u00a6\u00cc\u2580\u00d3\u00df\u00d4\u00d2\u00f5\u00d5\u00b5\u00fe\u00de\u00da\u00db\u00d9\u00fd\u00dd\u00af\u00b4\u00ad\u00b1\u2017\u00be\u00b6\u00a7\u00f7\u00b8\u00b0\u00a8\u00b7\u00b9\u00b3\u00b2\u25a0\u00a0",
    "latin1" => String(Char[Char(b) for b in 0x80:0xff]))
"Other names of the encodings (Python's aliases), lower-case without `-` and `_`."
const CODEC_ALIASES = Dict{String,String}(
    "utf8" => "utf8", "u8" => "utf8", "utf" => "utf8", "utf8sig" => "utf8sig", "utf16" => "utf16", "u16" => "utf16",
    "utf16le" => "utf16le", "utf16be" => "utf16be", "utf32" => "utf32", "u32" => "utf32", "utf32le" => "utf32le",
    "utf32be" => "utf32be", "ascii" => "ascii", "usascii" => "ascii", "646" => "ascii",
    "latin1" => "latin1", "latin" => "latin1", "l1" => "latin1", "iso88591" => "latin1", "8859" => "latin1", "cp819" => "latin1",
    "iso88592" => "iso88592", "latin2" => "iso88592", "l2" => "iso88592", "iso885915" => "iso885915", "latin9" => "iso885915",
    "l9" => "iso885915", "koi8r" => "koi8r", "macroman" => "macroman", "macintosh" => "macroman",
    "cp437" => "cp437", "ibm437" => "cp437", "437" => "cp437", "cp850" => "cp850", "ibm850" => "cp850", "850" => "cp850")
for n in ("1250", "1251", "1252", "1253", "1254", "1257")
    CODEC_ALIASES["cp" * n] = "cp" * n
    CODEC_ALIASES["windows" * n] = "cp" * n
end

"An encoding's name, as `CODEC_ALIASES` has it (a `CommandError` for one Juango doesn't have)."
function codec_name(enc)
    k = lowercase(replace(string(enc), r"[-_ ]" => ""))
    c = get(CODEC_ALIASES, k, nothing)
    c === nothing && throw(CommandError("LookupError: unknown encoding: $enc (Juango has utf-8, utf-8-sig, utf-16, utf-32 (-le, -be), " *
                                        "ascii, latin-1, iso-8859-2, iso-8859-15, cp1250-1254, cp1257, koi8-r, mac-roman, cp437 and cp850)"))
    c
end

"Text (UTF-8 bytes) in an encoding (`--encoding`: utf-8, the default, utf-16, latin-1, cp1252, ...)."
function encode_text(bytes::Vector{UInt8}, enc)
    enc === nothing && return bytes
    c = codec_name(enc)
    c == "utf8" && return bytes
    s = String(copy(bytes))
    c == "utf8sig" && return vcat(UInt8[0xef, 0xbb, 0xbf], bytes)
    if startswith(c, "utf16") || startswith(c, "utf32")
        units = startswith(c, "utf16") ? transcode(UInt16, s) : UInt32[UInt32(ch) for ch in s]
        be = endswith(c, "be")
        bom = !(endswith(c, "le") || be)          # (plain utf-16/utf-32: a byte-order mark, then little-endian, as Python on x86)
        out = UInt8[]
        w = sizeof(eltype(units))
        bom && (units = vcat(eltype(units)[0xfeff], units))
        for u in units, i in (be ? (w-1:-1:0) : (0:w-1))
            push!(out, UInt8((u >> (8i)) & 0xff))
        end
        return out
    end
    hi = c == "ascii" ? "" : SINGLE_BYTE_CODECS[c]
    table = Dict{Char,UInt8}(ch => UInt8(0x7f + i) for (i, ch) in enumerate(hi) if ch != '\ufffd')
    out = UInt8[]
    for (i, ch) in enumerate(s)
        if UInt32(ch) < 0x80
            push!(out, UInt8(UInt32(ch)))
        else
            b = get(table, ch, nothing)
            b === nothing && throw(CommandError("UnicodeEncodeError: '$enc' codec can't encode character '$ch' in position $(i - 1)"))
            push!(out, b)
        end
    end
    out
end

"Bytes in an encoding (`--encoding`) as UTF-8 bytes (a byte-order mark dropped)."
function decode_text(bytes::Vector{UInt8}, enc)
    enc === nothing && return bytes
    c = codec_name(enc)
    if c in ("utf8", "utf8sig")
        c == "utf8sig" && length(bytes) >= 3 && bytes[1:3] == UInt8[0xef, 0xbb, 0xbf] && return bytes[4:end]
        isvalid(String, bytes) || throw(CommandError("UnicodeDecodeError: the data isn't valid $enc"))
        return bytes
    end
    if startswith(c, "utf16") || startswith(c, "utf32")
        w = startswith(c, "utf16") ? 2 : 4
        be = endswith(c, "be")
        data = bytes
        if !(endswith(c, "le") || be) && length(data) >= w        # (the byte-order mark says which; little-endian without one)
            if w == 2 && data[1:2] == UInt8[0xfe, 0xff] || w == 4 && data[1:4] == UInt8[0, 0, 0xfe, 0xff]
                be = true; data = data[w+1:end]
            elseif w == 2 && data[1:2] == UInt8[0xff, 0xfe] || w == 4 && data[1:4] == UInt8[0xff, 0xfe, 0, 0]
                data = data[w+1:end]
            end
        end
        length(data) % w == 0 || throw(CommandError("UnicodeDecodeError: truncated $enc data"))
        units = [foldl((a, k) -> a << 8 | (be ? data[i+k] : data[i+w-1-k]), 0:w-1; init = UInt32(0)) for i in 1:w:length(data)]
        s = w == 2 ? transcode(String, UInt16.(units)) : String(Char[Char(u) for u in units])
        isvalid(s) || throw(CommandError("UnicodeDecodeError: the data isn't valid $enc"))
        return Vector{UInt8}(codeunits(s))
    end
    hi = c == "ascii" ? "" : collect(SINGLE_BYTE_CODECS[c])
    io = IOBuffer()
    for (i, b) in enumerate(bytes)
        ch = b < 0x80 ? Char(b) : (c == "ascii" ? '\ufffd' : hi[b - 0x7f])
        ch == '\ufffd' && throw(CommandError("UnicodeDecodeError: '$enc' codec can't decode byte 0x$(string(b; base = 16)) in position $(i - 1)"))
        print(io, ch)
    end
    take!(io)
end

register_command!("export"; help = "Export data from a specified resource or model in a chosen format.",
                  arguments = [arg("format"; help = "The export format: csv, xlsx, xls, tsv, ods, json, yaml or html."),
                               arg("resource"; help = "The model (app.Model) or a resource registered with register_resource!."),
                               arg("--encoding"; help = "The encoding of a text format (utf-8, the default; utf-16, latin-1, cp1252, ...).")]) do opts
    r = command_resource(opts.resource)
    fmt = command_format(opts.format, nothing)
    data = export_data(r; format = fmt)
    fmt in (:xlsx, :xls, :ods) || (data = encode_text(data, opts.encoding))
    io = cmd_stdout()
    if fmt in (:xlsx, :xls, :ods) && io isa Base.TTY
        println(cmd_stderr(), "This is a binary format and your terminal does not support binary data. Redirect the output to a file.")
        throw(CommandError("binary output to a terminal"))
    end
    write(io, data)
    nothing
end

register_command!("import"; help = "Import data from various formats into a specified model.",
                  arguments = [arg("resource"; help = "The model (app.Model) or a resource registered with register_resource!."),
                               arg("import_file_name"; help = "The file to import from (use \"-\" for stdin)."),
                               arg("--noinput", "--no-input"; action = :store_false, dest = :interactive, help = "Do NOT prompt the user for input of any kind."),
                               arg("--raise-errors"; action = :store_true, help = "Raise errors if encountered during execution."),
                               arg("-n", "--dry-run"; action = :store_true, help = "Perform a dry run without making any changes."),
                               arg("--format"; help = "The data format (guessed from the file name if not given)."),
                               arg("--encoding"; help = "The character encoding of the data (utf-8, the default; utf-16, latin-1, cp1252, ...).")]) do opts
    if opts.interactive
        print(cmd_stdout(), "Are you sure you want to import the data? [yes/no]: ")
        strip(readline(command_io().stdin)) == "yes" || throw(CommandError("Import cancelled."))
    end
    r = command_resource(opts.resource)
    fmt = command_format(opts.format, opts.import_file_name == "-" ? nothing : opts.import_file_name)
    fmt in IMPORT_FORMATS_READABLE || throw(CommandError("The $fmt format can't be imported."))
    data = opts.import_file_name == "-" ? read(command_io().stdin) : read(opts.import_file_name)
    fmt in (:xlsx, :xls, :ods) || (data = decode_text(data, opts.encoding))
    res = import_data(r, data; format = fmt, dry_run = opts.dry_run, raise_errors = opts.raise_errors)
    opts.dry_run && println(cmd_stderr(), "Dry run: no changes were made.")
    if has_errors(res)
        for e in res.errors
            println(cmd_stderr(), e)
        end
        for x in res.rows
            x.kind in (:invalid, :error) || continue
            println(cmd_stderr(), "Line $(x.number): ", join(["$k: $(join(v, " "))" for (k, v) in x.errors], "; "))
        end
        throw(CommandError("Import errors!"))
    end
    t = res.totals
    println(cmd_stdout(), "Import finished: $(get(t, :new, 0)) new, $(get(t, :update, 0)) updated, $(get(t, :delete, 0)) deleted, $(get(t, :skip, 0)) skipped.")
end

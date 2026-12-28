import Foundation
import Testing
@testable import RawEditHighlight

// Taken over from ThinkNodes (ThinkCoreTests/HighlightTests.swift) with the scanners; the tests of the
// HTML output, which RawEdit does not have, are replaced by checks on the tokens themselves.

/// The tokens' kind and text in a readable form: `k:true`.
private func marks(_ source: String, _ ext: String) -> [String] {
    let bytes = Array(source.utf8)
    return (CodeHighlight.tokens(source, ext: ext) ?? []).map {
        $0.kind.rawValue + ":" + String(decoding: bytes[$0.range], as: UTF8.self)
    }
}

@Test func highlightKnowsItsLanguages() {
    #expect(CodeHighlight.supports("json") && CodeHighlight.supports("CSS"))
    for ext in ["js", "mjs", "cjs", "swift", "html", "htm", "xml", "svg", "plist", "md", "markdown"] { #expect(CodeHighlight.supports(ext)) }
    for ext in ["conf", "ini", "toml", "YAML", "yml", "service", "timer", "properties", "sh", "bash", "zsh", "bats"] { #expect(CodeHighlight.supports(ext)) }
    #expect(CodeLanguageKind.conf.isRestartable && CodeLanguageKind.shell.isRestartable)
    #expect(!CodeHighlight.supports("py") && !CodeHighlight.supports(""))
    #expect(CodeHighlight.tokens("a = 1", ext: "py") == nil)
}

@Test func languageOfAPath() {
    #expect(CodeHighlight.language(forPath: "/tmp/a.b/data.JSON") == .json)
    #expect(CodeHighlight.language(forPath: "page.xhtml") == .xml)
    #expect(CodeHighlight.language(forPath: "C:\\x\\style.css") == .css)
    #expect(CodeHighlight.language(forPath: "/tmp/a.json/notes") == nil)
    #expect(CodeHighlight.language(forPath: "/tmp/.json") == nil)
    #expect(CodeHighlight.language(forPath: "notes.txt") == nil)
    #expect(CodeHighlight.language(forPath: "json") == nil)
    #expect(CodeHighlight.language(forPath: "a.") == nil)

    // RawEdit: the extensions of the configuration and shell languages, and whole file names.
    #expect(CodeHighlight.language(forPath: "/etc/systemd/system/app.service") == .conf)
    #expect(CodeHighlight.language(forPath: "docker-compose.YML") == .conf)
    #expect(CodeHighlight.language(forPath: "/usr/local/bin/run.sh") == .shell)
    for name in ["fstab", "hosts.allow", "sshd_config", "sources.list", "locale.gen", ".gitignore", ".editorconfig", ".env", ".env.local", "config"] {
        #expect(CodeHighlight.language(forPath: "/etc/" + name) == .conf, "\(name)")
    }
    for name in [".bashrc", ".profile", "zshenv", "PKGBUILD", ".envrc", "C:\\x\\.zshrc"] {
        #expect(CodeHighlight.language(forPath: name) == .shell, "\(name)")
    }
    // The extension comes first; names match as they are, whole.
    #expect(CodeHighlight.language(forPath: "/tmp/config.json") == .json)
    #expect(CodeHighlight.language(forPath: "/tmp/.env.json") == .json)
    #expect(CodeHighlight.language(forPath: "/tmp/hosts.txt") == nil)
    #expect(CodeHighlight.language(forPath: "/tmp/pkgbuild") == nil)
    #expect(CodeHighlight.language(forPath: "/tmp/myfstab") == nil)
    #expect(CodeHighlight.language(forPath: "/tmp/.env.") == nil)
    #expect(CodeHighlight.language(forPath: "/tmp/fstab/notes") == nil)
}

@Test func languageOfAShebangLine() {
    func language(_ text: String) -> CodeLanguageKind? { CodeHighlight.language(forShebang: Array(text.utf8)) }
    for line in [
        "#!/bin/sh", "#!/bin/bash\necho", "#! /usr/bin/zsh -f\n", "#!/usr/bin/env bash\n", "#!/usr/bin/env -S bash -e\n",
        "#!/usr/bin/env -i PATH=/bin LANG=C ksh93\n", "#!/bin/dash\r\n", "#!sh", "#!/usr/local/bin/mksh", "#!/bin/ash", "#!/bin/pdksh",
        "#!/bin/ksh\n#!/usr/bin/node\n",
    ] {
        #expect(language(line) == .shell, "\(line)")
    }
    for line in [
        "", "#", "#!", "#!\n/bin/sh", "#!/usr/bin/node\n", "#!/usr/bin/env python3\n", "#!/usr/bin/env\n", "#!/usr/bin/env -S\nsh",
        " #!/bin/sh", "#/bin/sh", "echo\n#!/bin/sh\n", "#!/bin/shx", "#!/bin/fish", "#!/bin/sh/x", "#!/usr/bin/env FOO=sh\n", "#!\u{1}\u{2}",
    ] {
        #expect(language(line) == nil, "\(line)")
    }
}

@Test func highlightConf() {
    // The start of a line: comments, sections, tags, keys, directives.
    #expect(marks("# one\n  ; two\n[Unit]\n[[servers]]\n[remote \"origin\"]\n", "conf") == [
        "c:# one", "c:; two", "o:[", "t:Unit", "o:]", "o:[[", "t:servers", "o:]]", "o:[", "t:remote", "s:\"origin\"", "o:]",
    ])
    #expect(marks("<VirtualHost *:80>\n  ServerName example.com\n</VirtualHost>\n", "conf") == [
        "o:<", "t:VirtualHost", "o::", "n:80", "o:>", "k:ServerName", "o:</", "t:VirtualHost", "o:>",
    ])
    #expect(marks("Key=1\nkey.name = x\nkey: v\nlast:\n- item: 2\n  - - deep: 3\n- Plain words\n", "yaml") == [
        "p:Key", "o:=", "n:1", "p:key.name", "o:=", "p:key", "o::", "p:last", "o::", "p:item", "o::", "n:2", "p:deep", "o::", "n:3",
    ])
    // A colon only separates before white space; a directive begins with a letter and has something after it.
    #expect(marks("http://example.com/x y\nroot:x:0:0\nPort 22\nPermitRootLogin no\nalone\nword \n", "conf") == [
        "o::", "o::", "o::", "n:0", "o::", "n:0", "k:Port", "n:22", "k:PermitRootLogin", "k:no",
    ])
    // Lines of fstab, crontab, hosts and ignore files stay as they are, but for their numbers.
    #expect(marks("/dev/sda1 / ext4 defaults 0 1\n*/5 * * * * root /bin/job\n127.0.0.1 localhost\n*.log\nnode_modules/\n", "conf") == [
        "n:0", "n:1", "n:127.0.0.1",
    ])
    #expect(marks("UUID=abc-1 /home ext4 defaults,noatime 0 2", "conf") == ["p:UUID", "o:=", "o:,", "n:0", "n:2"])
    // Values: strings, numbers with units, constants, variables, punctuation.
    #expect(marks("a = \"x # y\" 'z' it's\nb = 30s 10M 0644 1.2.3 50% 0xFF -5 +2 12abcd 2026-12-28 1x.y\n", "ini") == [
        "p:a", "o:=", "s:\"x # y\"", "s:'z'", "p:b", "o:=", "n:30s", "n:10M", "n:0644", "n:1.2.3", "n:50%", "n:0xFF", "n:-5", "n:+2",
    ])
    #expect(marks("c = True, OFF; none Null yes no on off truely on-failure\nd = $HOME/${APP_NAME}/x $ ${open\n", "toml") == [
        "p:c", "o:=", "k:True", "o:,", "k:OFF", "o:;", "k:none", "k:Null", "k:yes", "k:no", "k:on", "k:off", "p:d", "o:=", "p:$HOME",
        "p:${APP_NAME}", "o:{",
    ])
    #expect(marks("e = [1, {f = 2}]\nserver { listen 80; }\n", "conf") == [
        "p:e", "o:=", "o:[", "n:1", "o:,", "o:{", "o:=", "n:2", "o:}]", "k:server", "o:{", "n:80", "o:;", "o:}",
    ])
    // `#` inside a line: a comment after white space, unless it is a colour; `;` is none.
    #expect(marks("x = 1 # note\ny = a#b #fff #ffcc00 #12345678 #ffg #12345 rest\nz=#abc;#abcd\nw = 1 ; 2\n", "conf") == [
        "p:x", "o:=", "n:1", "c:# note", "p:y", "o:=", "n:#fff", "n:#ffcc00", "n:#12345678", "c:#ffg #12345 rest", "p:z", "o:=",
        "n:#abc", "o:;", "n:#abcd", "p:w", "o:=", "n:1", "o:;", "n:2",
    ])
    // Brackets that are a list, not a section; a key that is too long to be one.
    #expect(marks("[a, b]\n[open\n" + String(repeating: "k", count: 60) + " = 1\n", "conf") == ["o:[", "o:,", "o:]", "o:[", "o:=", "n:1"])
}

@Test func highlightShell() {
    #expect(marks("#!/bin/sh\n# note\nFOO=bar N=1 cmd arg # tail\nexport A=1\n", "sh") == [
        "c:#!/bin/sh", "c:# note", "p:FOO", "p:N", "n:1", "c:# tail", "f:export",
    ])
    // Strings: single quotes take everything, double quotes keep the expansions, over lines.
    #expect(marks("echo 'a $x \\' \"b $x ${y:-1} $1 $@ $# $? \\$z\nc\" $'d\\'e' $\"f\"", "sh") == [
        "f:echo", "s:'a $x \\'", "s:\"b ", "p:$x", "s: ", "p:${y:-1}", "s: ", "p:$1", "s: ", "p:$@", "s: ", "p:$#", "s: ", "p:$?",
        "s: \\$z\nc\"", "s:$'d\\'e'", "s:$\"f\"",
    ])
    // Command substitution: what is inside is code, also inside a string (with strings of its own).
    #expect(marks("x=$(ls -l | wc) y=`pwd`\necho \"n: $(basename \"$f\" .txt) `date`\"", "bash") == [
        "p:x", "o:$(", "o:|", "o:)", "p:y", "o:`", "f:pwd", "o:`", "f:echo", "s:\"n: ", "o:$(", "s:\"", "p:$f", "s:\"", "o:)", "s: ", "o:`",
        "o:`", "s:\"",
    ])
    // Reserved words and built-ins only where a command is expected.
    #expect(marks("if [ -f x ]; then echo if then; elif ! test -d y; then exit 1; else :; fi", "sh") == [
        "k:if", "f:[", "o:;", "k:then", "f:echo", "o:;", "k:elif", "k:!", "f:test", "o:;", "k:then", "f:exit", "n:1", "o:;", "k:else", "f::",
        "o:;", "k:fi",
    ])
    #expect(marks("while read l; do x=$((x + 1)); done < f 2>&1\nuntil false; do break; done | cat", "sh") == [
        "k:while", "f:read", "o:;", "k:do", "p:x", "o:$((", "o:+", "n:1", "o:));", "k:done", "o:<", "n:2", "o:>&", "n:1",
        "k:until", "f:false", "o:;", "k:do", "f:break", "o:;", "k:done", "o:|",
    ])
    // `in` is reserved as the third word of for, case and select only.
    #expect(marks("for i in 1 in; do echo in; done\ncase $(uname) in a|b) echo in ;; esac\nselect o in a; do :; done\nls in", "sh") == [
        "k:for", "k:in", "n:1", "o:;", "k:do", "f:echo", "o:;", "k:done", "k:case", "o:$(", "o:)", "k:in", "o:|", "o:)", "f:echo", "o:;;",
        "k:esac", "k:select", "k:in", "o:;", "k:do", "f::", "o:;", "k:done",
    ])
    // Functions, groups, tests, arithmetic.
    #expect(marks("foo() { return 0; }\nfunction bar { :; }\nbaz ()\n(( i++ )); [[ $a == b ]] && { x; }", "bash") == [
        "f:foo", "o:()", "k:{", "f:return", "n:0", "o:;", "k:}", "k:function", "f:bar", "k:{", "f::", "o:;", "k:}", "f:baz", "o:()",
        "o:((", "o:++", "o:));", "k:[[", "p:$a", "k:]]", "o:&&", "k:{", "o:;", "k:}",
    ])
    // `#` inside a word is part of it; braces that are not reserved words are punctuation.
    #expect(marks("echo a#b ${#v} ${v#x} c\\#d \"#e\" x{1,2}y # f", "sh") == [
        "f:echo", "p:${#v}", "p:${v#x}", "s:\"#e\"", "o:{", "o:}", "c:# f",
    ])
    // Here-documents: the body is string; expansions only if the delimiter is not quoted; `<<-` strips tabs.
    #expect(marks("cat <<EOF | tr a b\nx $y ${z} $(w) # 'q'\n EOF\nEOF\necho ok", "sh") == [
        "o:<<", "s:EOF", "o:|", "s:x ", "p:$y", "s: ", "p:${z}", "s: $(w) # 'q'\n EOF\nEOF", "f:echo",
    ])
    #expect(marks("cat <<-'E' <<\\F << \"G H\"\n\t$a\n\tE\n$b\nF\nG H\necho", "sh") == [
        "o:<<-", "s:'E'", "o:<<", "s:\\F", "o:<<", "s:\"G H\"", "s:\t$a\n\tE", "s:$b\nF", "s:G H", "f:echo",
    ])
    // What is not a here-document: a here-string, a shift, a number after `<<`.
    #expect(marks("cat <<< \"s\"\necho $((1 << n)) 1 << 2\n((x = y << z))\necho", "sh") == [
        "o:<<<", "s:\"s\"", "f:echo", "o:$((", "n:1", "o:<<", "o:))", "n:1", "o:<<", "n:2", "o:((", "o:=", "o:<<", "o:))", "f:echo",
    ])
    // Redirections and process substitution.
    #expect(marks("a > f 2>> g &> h <&3 >| i; diff <(b) >(c) &", "sh") == [
        "o:>", "n:2", "o:>>", "o:&>", "o:<&", "n:3", "o:>|", "o:;", "o:<(", "o:)", "o:>(", "o:)", "o:&",
    ])
    // A backslash keeps the line going: what follows is not where a command is expected.
    #expect(marks("echo a \\\n  if b\nif c", "sh") == ["f:echo", "k:if"])
}

@Test func highlightJSON() {
    #expect(marks(#"{"a": 1, "b" : [true, null, -2.5e+3, "x\"y"]}"#, "json") == [
        "o:{", "p:\"a\"", "o::", "n:1", "o:,", "p:\"b\"", "o::", "o:[", "k:true", "o:,", "k:null", "o:,", "n:-2.5e+3", "o:,",
        "s:\"x\\\"y\"", "o:]}",
    ])
    // Megjegyzés (JSONC), ékezetes szöveg, lezáratlan szöveg a sor végéig.
    #expect(marks("// jegyzet\n{\"név\": \"árvíztűrő\"} /* vége */", "json") == [
        "c:// jegyzet", "o:{", "p:\"név\"", "o::", "s:\"árvíztűrő\"", "o:}", "c:/* vége */",
    ])
    #expect(marks("[\"nyitott\n, 3]", "json") == ["o:[", "s:\"nyitott", "o:,", "n:3", "o:]"])
    // Ismeretlen szó színezetlen marad; a szóba ágyazott szám nem szám.
    #expect(marks("[igen, a1, falsey]", "json") == ["o:[", "o:,", "o:,", "o:]"])
}

@Test func highlightCSS() {
    #expect(marks("a.b:hover > #id, * { color: red; margin: -1.5px 10% 0 !important }", "css") == [
        "t:a.b:hover", "o:>", "t:#id", "o:,", "t:*", "o:{", "p:color", "o::", "o:;", "p:margin", "o::", "n:-1.5px", "n:10%", "n:0",
        "k:!important", "o:}",
    ])
    // @-szabály, egymásba ágyazás: a blokkon belüli szelektor nem tulajdonság.
    #expect(marks("@media (min-width: 700px) { .a { b:hover { top: 0 } } }", "css") == [
        "k:@media", "o:(", "o::", "n:700px", "o:)", "o:{", "t:.a", "o:{", "t:b:hover", "o:{", "p:top", "o::", "n:0", "o:}", "o:}", "o:}",
    ])
    // Függvény, saját tulajdonság, szín, szöveg, megjegyzés; az url(…) pontosvesszője nem zárja a deklarációt.
    #expect(marks("/* x */ p { --gap: 4px; background: url(data:a;b) var(--gap) #fff \"é;\" }", "css") == [
        "c:/* x */", "t:p", "o:{", "p:--gap", "o::", "n:4px", "o:;", "p:background", "o::", "f:url", "o:(", "s:data:a;b", "o:)",
        "f:var", "o:(", "p:--gap", "o:)", "n:#fff", "s:\"é;\"", "o:}",
    ])
    #expect(marks("@import \"a.css\";\n@charset 'utf-8';", "css") == ["k:@import", "s:\"a.css\"", "o:;", "k:@charset", "s:'utf-8'", "o:;"])
}

/// Hibás, lezáratlan vagy értelmetlen bemenet: a szakaszok mindig sorban, átfedés nélkül, a forráson belül maradnak.
@Test func highlightTokensStayOrderedOnBrokenInput() {
    let source = "{\"<b>&\": \"é>\"}"
    let broken = ["", "}", "{{{", "a { b: url(", "/* nyitott", "\"", "a:b:c;;}}{{ @ ! # - .", "((((;;;;", "é\u{1F600}{\u{0}}", "x\\",
                  "`a${`b${", "\"a\\(\"b\\(", "#\"\"\"x", "<script>`${", "<style>a{", "<a b='c", "<!--", "</", "a / b /", "'\\é", "\"\\é\"é",
                  String(repeating: "`${", count: 3000), String(repeating: "\"\\(", count: 3000), String(repeating: "/*", count: 3000),
                  // RawEdit: for the shell and configuration scanners.
                  "\"$(\"$(", "<<EOF\nx", "<<", "<<-'", "$((1", "((", "${a", "$", "`", "\"`", "[x", "[[", "<a", "- ", "a = ${", "#fff",
                  String(repeating: "\"$(", count: 3000), String(repeating: "$((", count: 3000), String(repeating: "\"`", count: 3000),
                  String(repeating: "<<E ", count: 3000), String(repeating: "${", count: 3000)]
    for text in broken + broken.map({ $0 + "\n" + source }) {
        for ext in ["json", "css", "js", "swift", "html", "xml", "md", "conf", "sh"] {
            let count = text.utf8.count
            var position = 0
            for token in CodeHighlight.tokens(text, ext: ext) ?? [] {
                #expect(token.range.lowerBound >= position && token.range.upperBound <= count && !token.range.isEmpty, "\(ext): \(text.prefix(40))")
                position = token.range.upperBound
            }
        }
    }
}

@Test func highlightJavaScript() {
    #expect(marks("// x\nconst a = new Map(); let n = 0x1F + 1e-3;", "js") == [
        "c:// x", "k:const", "o:=", "k:new", "t:Map", "o:();", "k:let", "o:=", "n:0x1F", "o:+", "n:1e-3", "o:;",
    ])
    // Osztás és reguláris kifejezés: érték után osztás, írásjel vagy kulcsszó után reguláris kifejezés.
    #expect(marks("x = a / b / c; y = /[/]\\/+/gi.test(s); return /re/", "js") == [
        "o:=", "o:/", "o:/", "o:;", "o:=", "s:/[/]\\/+/gi", "o:.", "f:test", "o:(", "o:);", "k:return", "s:/re/",
    ])
    // Sablonszöveg beágyazással; a beágyazott kapcsos zárójel nem zárja a beágyazást. Az objektumkulcs tulajdonság.
    #expect(marks("`a ${f({b: 1})} c` + 'd'", "js") == [
        "s:`a ", "o:${", "f:f", "o:({", "p:b", "o::", "n:1", "o:})}", "s: c`", "o:+", "s:'d'",
    ])
    // Vezérlő zárójel és blokk után reguláris kifejezés, objektum után osztás.
    #expect(marks("if (x) /a/.test(y); f() {}\n/b/; z = {c: 1} / 2", "js") == [
        "k:if", "o:(", "o:)", "s:/a/", "o:.", "f:test", "o:(", "o:);", "f:f", "o:()", "o:{}", "s:/b/", "o:;", "o:=", "o:{", "p:c", "o::", "n:1", "o:}",
        "o:/", "n:2",
    ])
    // Pont utáni név nem kulcsszó; érték jellegű kulcsszó után a `/` osztás.
    #expect(marks("Array.from(x).default; this / 2", "js") == ["t:Array", "o:.", "f:from", "o:(", "o:).", "p:default", "o:;", "k:this", "o:/", "n:2"])
}

@Test func highlightSwift() {
    #expect(marks("@MainActor final class A: B { var n = 1_000.5 /* a /* b */ c */ }", "swift") == [
        "k:@MainActor", "k:final", "k:class", "t:A", "o::", "t:B", "o:{", "k:var", "o:=", "n:1_000.5", "c:/* a /* b */ c */", "o:}",
    ])
    // Szövegbeágyazás, benne szöveggel és zárójellel; nyers szöveg; többsoros szöveg.
    #expect(marks(##"let s = "a \(f("b") + (1)) c" + #"x\(y)"\#(z)"# "##, "swift") == [
        "k:let", "o:=", "s:\"a ", "o:\\(", "f:f", "o:(", "s:\"b\"", "o:)", "o:+", "o:(", "n:1", "o:))", "s: c\"", "o:+",
        "s:#\"x\\(y)\"", "o:\\#(", "o:)", "s:\"#",
    ])
    #expect(marks("\"\"\"\nsor \"idézet\"\n\"\"\" + x", "swift") == ["s:\"\"\"\nsor \"idézet\"\n\"\"\"", "o:+"])
    // Helyzetfüggő kulcsszó névként; pont utáni tag; fordítási utasítás.
    #expect(marks("#if DEBUG\nlist.prefix(3).count; set = [.red]; get { self }", "swift") == [
        "k:#if", "t:DEBUG", "o:.", "f:prefix", "o:(", "n:3", "o:).", "p:count", "o:;", "o:=", "o:[.", "p:red", "o:];", "k:get", "o:{", "k:self", "o:}",
    ])
}

@Test func highlightHTML() {
    #expect(marks("<!DOCTYPE html><!-- j --><a href=\"x\" hidden>T &amp; U</a><br/>", "html") == [
        "k:<!DOCTYPE html>", "c:<!-- j -->", "o:<", "t:a", "p:href", "o:=", "s:\"x\"", "p:hidden", "o:>", "k:&amp;", "o:</", "t:a", "o:><", "t:br", "o:/>",
    ])
    // Beágyazott nyelvek: a script JavaScript (JSON típusnál JSON), a style CSS; a záró címke után újra HTML.
    #expect(marks("<style>a { top: 0 }</STYLE><script>let x = '</b>';</script><p>", "html") == [
        "o:<", "t:style", "o:>", "t:a", "o:{", "p:top", "o::", "n:0", "o:}</", "t:STYLE", "o:><", "t:script", "o:>",
        "k:let", "o:=", "s:'</b>'", "o:;</", "t:script", "o:><", "t:p", "o:>",
    ])
    #expect(marks("<script type=\"application/json\">{\"a\": null}</script>", "html") == [
        "o:<", "t:script", "p:type", "o:=", "s:\"application/json\"", "o:>{", "p:\"a\"", "o::", "k:null", "o:}</", "t:script", "o:>",
    ])
}

@Test func highlightXML() {
    #expect(marks("<?xml version=\"1.0\"?>\n<a:b c='1'><![CDATA[x < y]]>&#38;</a:b>", "xml") == [
        "k:<?xml version=\"1.0\"?>", "o:<", "t:a:b", "p:c", "o:=", "s:'1'", "o:><![CDATA[", "s:x < y", "o:]]>", "k:&#38;", "o:</", "t:a:b", "o:>",
    ])
}

/// A színezés egyezzen a közös tesztkészlettel (ugyanaz a fájl, mint a ThinkNodes-ban). Rövid esetek a szakaszok
/// teljes listájával, mintafájlok a szakaszok számával és ellenőrző összegével (FNV-1a).
@Test(.timeLimit(.minutes(1))) func highlightMatchesSharedFixtures() throws {
    struct Fixture: Decodable {
        struct Case: Decodable { var ext: String, source: String, marks: [String] }
        struct Sample: Decodable { var file: String, count: Int, checksum: UInt32 }
        /// Ismétlődő, le nem zárt jelek (`source` × `count`): az újraolvasás kerete nélkül elszálló futásidő.
        struct Flood: Decodable { var ext: String, source: String, count: Int, marks: Int, checksum: UInt32 }
        var cases: [Case], samples: [Sample], floods: [Flood]
    }
    let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
    let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: fixtures.appendingPathComponent("highlight.json")))
    #expect(fixture.cases.count >= 150 && fixture.samples.count == 6)
    for item in fixture.cases {
        #expect(marks(item.source, item.ext) == item.marks, "\(item.ext): \(item.source.prefix(60))")
    }
    for sample in fixture.samples {
        let source = try String(contentsOf: fixtures.appendingPathComponent("highlight/" + sample.file), encoding: .utf8)
        let list = marks(source, (sample.file as NSString).pathExtension), hash = checksum(list)
        #expect(list.count == sample.count, "\(sample.file): szakaszok száma")
        #expect(hash == sample.checksum, "\(sample.file): ellenőrző összeg")
    }
    #expect(fixture.floods.count >= 15)
    for flood in fixture.floods {
        let list = marks(String(repeating: flood.source, count: flood.count), flood.ext)
        #expect(list.count == flood.marks && checksum(list) == flood.checksum, "\(flood.ext): \(flood.source) × \(flood.count)")
    }
}

private func checksum(_ list: [String]) -> UInt32 {
    var hash: UInt32 = 0x811c9dc5
    for item in list {
        for byte in item.utf8 { hash = (hash ^ UInt32(byte)) &* 0x01000193 }
        hash = (hash ^ 1) &* 0x01000193
    }
    return hash
}

/// Restarts: scanning from any reported place on its own gives the tokens that the whole scan gave from
/// there on. (This is what lets the editor colour a part of a file, and carry on after an edit.)
@Test func scanningFromARestartGivesTheSameTokens() throws {
    let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/highlight")
    for (file, language) in [
        ("sample.json", CodeLanguageKind.json), ("sample.html", .html), ("sample.css", .css),
        // RawEdit's own samples for its own languages.
        ("sample.conf", .conf), ("sample.sh", .shell),
    ] {
        let bytes = Array(try Data(contentsOf: fixtures.appendingPathComponent(file)))
        var whole = CodeScanner(bytes: bytes)
        language.scan(&whole)
        #expect(whole.restarts.count > bytes.count / 4096, "\(file)")
        #expect(whole.restarts == whole.restarts.sorted())
        for restart in whole.restarts {
            var part = CodeScanner(bytes: Array(bytes[restart...]))
            language.scan(&part)
            // Neighbours of one kind are joined, so the first token may have begun before the restart.
            var expected = whole.tokens.filter { $0.range.upperBound > restart }
            if let first = expected.first, first.range.lowerBound < restart {
                expected[0].range = restart..<first.range.upperBound
            }
            let got = part.tokens.map { CodeToken(kind: $0.kind, range: $0.range.lowerBound + restart..<$0.range.upperBound + restart) }
            #expect(got == expected, "\(file) from \(restart)")
        }
        if language == .conf || language == .shell {
            // These restart at the start of a line only; in the shell not where the line before goes on,
            // nor inside a string over lines or a here-document.
            for restart in whole.restarts where restart > 0 {
                var lineStart = restart
                while lineStart > 0, bytes[lineStart - 1] == 0x20 || bytes[lineStart - 1] == 0x09 { lineStart -= 1 }
                #expect(bytes[lineStart - 1] == 0x0A, "\(file) at \(restart)")
                #expect(lineStart < 2 || bytes[lineStart - 2] != UInt8(ascii: "\\"), "\(file) at \(restart)")
                let inside = whole.tokens.first { $0.range.lowerBound < restart && $0.range.upperBound > restart }
                #expect(inside == nil, "\(file) at \(restart)")
            }
            #expect(whole.restarts.count >= 8, "\(file)")
        }
    }
    // The other languages keep state between rounds and report none.
    for (file, language) in [("sample.js", CodeLanguageKind.javaScript), ("sample.swift", .swift), ("sample.md", .markdown)] {
        var scanner = CodeScanner(bytes: Array(try Data(contentsOf: fixtures.appendingPathComponent(file))))
        language.scan(&scanner)
        #expect(scanner.restarts.isEmpty && !language.isRestartable, "\(file)")
    }
}

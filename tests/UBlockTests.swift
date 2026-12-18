import Foundation

func registerUBlockTests() {
    test("uBlock lists: !#if blocks are worked out, and !#include files beside the list are asked for") {
        let list = """
        a##.one
        !#if env_mobile
        b##.mobile
        !#else
        c##.desktop
        !#endif
        !#if !env_firefox && (env_safari || cap_html_filtering)
        d##.safari
        !#include more.txt
        !#endif
        !#include ../elsewhere.txt
        !#include https://evil.example/x.txt
        """
        let out = UBlockCore.preprocess(list)
        expect(out.text.contains("a##.one") && out.text.contains("c##.desktop") && out.text.contains("d##.safari"), "kept: \(out.text)")
        expect(!out.text.contains("b##.mobile"), "mobile-only left out")
        expect(out.includes == ["more.txt"], "only a file beside the list (got \(out.includes))")
        expect(!UBlockCore.evaluate("cap_html_filtering") && UBlockCore.evaluate("!env_mobile") && UBlockCore.evaluate("env_safari || x"), "conditions")
    }
    test("uBlock scriptlet arguments split as uBlock splits them") {
        expect(UBlockCore.arguments("json-prune, a b, , c") == ["json-prune", "a b", "", "c"], "plain")
        expect(UBlockCore.arguments(#"set-constant, 'x, y', "z""#) == ["set-constant", "x, y", "z"], "quoted commas")
        expect(UBlockCore.arguments(#"abort, a\,b, /\/player(\?|$)/"#) == ["abort", "a,b", #"/\/player(\?|$)/"#], "escapes")
        expect(UBlockCore.arguments("") == [], "none")
    }
    test("uBlock scriptlet filters match sites, entities and exceptions") {
        let list = """
        youtube.com##+js(json-prune, adPlacements)
        google.*##+js(set-constant, ads, false)
        ~music.youtube.com,youtube.com##+js(nowoif)
        music.youtube.com#@#+js(json-prune, adPlacements)
        ##+js(never-generic)
        #@#+js(set-constant, ads, false)
        nocode.example#@#+js()
        nocode.example##+js(nowoif)
        """
        let index = UBlockCore.Index(lists: [list], aliases: ["nowoif.js": "no-window-open-if.js"])
        let www = index.scriptlets(for: "www.youtube.com")
        expect(www.contains(["json-prune.js", "adPlacements"]) && www.contains(["no-window-open-if.js"]), "a site's own, alias made whole: \(www)")
        expect(index.scriptlets(for: "music.youtube.com").isEmpty, "excepted and negated")
        expect(index.scriptlets(for: "www.google.co.uk").isEmpty, "a global exception wins over google.*")
        expect(index.scriptlets(for: "example.org").isEmpty, "no generic scriptlets (as uBlock)")
        expect(index.scriptlets(for: "nocode.example").isEmpty, "#@#+js() switches them all off")
    }
    test("uBlock scriptlet code: helpers once, each call guarded, trusted ones only from trusted lists") {
        let helper = UBlockScriptlet(name: "safe-self.fn", fnName: "safeSelf", code: "function safeSelf() { return {}; }", dependencies: [], world: "MAIN", trusted: false, aliases: [])
        let prune = UBlockScriptlet(name: "json-prune.js", fnName: "jsonPrune", code: "function jsonPrune(a) { safeSelf(); }", dependencies: ["safe-self.fn"], world: "MAIN", trusted: false, aliases: [])
        let rewrite = UBlockScriptlet(name: "trusted-replace.js", fnName: "trustedReplace", code: "function trustedReplace() {}", dependencies: [], world: "ISOLATED", trusted: true, aliases: [])
        let catalog = [helper.name: helper, prune.name: prune, rewrite.name: rewrite]
        let calls = [["json-prune.js", "a\"b"], ["json-prune.js", "c"], ["trusted-replace.js"]]
        let code = UBlockCore.code(for: calls, catalog: catalog, trusted: true)
        expect(code.main?.components(separatedBy: "function safeSelf").count == 2, "helper once")
        expect(code.main?.contains(#"try { jsonPrune("a\"b"); } catch { }"#) == true, "arguments as string literals: \(code.main ?? "")")
        expect(code.isolated?.contains("trustedReplace()") == true, "isolated world apart")
        expect(UBlockCore.code(for: calls, catalog: catalog, trusted: false).isolated == nil, "trusted scriptlets need a trusted list")
    }
    test("uBlock modules: imports resolved within src/js, exports returned, scriptlets read out") {
        expect(UBlockCore.resolve("./base.js", from: "resources/json-prune.js") == "resources/base.js", "same folder")
        expect(UBlockCore.resolve("../urlskip.js", from: "resources/x.js") == "urlskip.js", "one up")
        expect(UBlockCore.resolve("../../etc.js", from: "resources/x.js") == nil, "never outside src/js")
        var modules = [
            "resources/base.js": "export const registeredScriptlets = [];\nexport const registerScriptlet = (fn, d) => { d.fn = fn; fn.details = d; registeredScriptlets.push(d); };",
            "resources/safe-self.js": "import { registerScriptlet } from './base.js';\nexport function safeSelf() { return 1; }\nregisterScriptlet(safeSelf, { name: 'safe-self.fn' });",
        ]
        var scriptlets = "import { registeredScriptlets } from './base.js';\nimport { safeSelf } from './safe-self.js';\nimport { registerScriptlet as reg } from './base.js';\n"
        for i in 0..<25 { scriptlets += "function s\(i)() { safeSelf(); }\nreg(s\(i), { name: 's\(i).js', dependencies: [safeSelf] });\n" }
        scriptlets += "function jp() {}\nreg(jp, { name: 'json-prune.js', aliases: ['jp.js'], world: 'ISOLATED', requiresTrust: true });\nexport const builtinScriptlets = registeredScriptlets;"
        modules["resources/scriptlets.js"] = scriptlets
        expect(UBlockCore.imports(of: scriptlets, at: "resources/scriptlets.js").sorted() == ["resources/base.js", "resources/base.js", "resources/safe-self.js"], "imports found")
        do {
            let list = try UBlockCore.catalog(from: modules)
            let s0 = list.first { $0.name == "s0.js" }, jp = list.first { $0.name == "json-prune.js" }
            expect(s0?.dependencies == ["safe-self.fn"] && s0?.fnName == "s0" && s0?.code.contains("safeSelf()") == true, "dependencies by name, code kept")
            expect(jp?.world == "ISOLATED" && jp?.trusted == true && jp?.aliases == ["jp.js"], "world, trust and aliases")
        } catch { expect(false, "catalog: \(error)") }
        expect((try? UBlockCore.catalog(from: ["resources/scriptlets.js": "this is not javascript ("])) == nil, "broken code is refused")
    }
}

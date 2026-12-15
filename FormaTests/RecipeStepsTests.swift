import Foundation
import Testing

/// Recipes saved by Forma 1.5 must decode and behave exactly as before; the tool steps are optional, tolerant extras.
@Suite("Lot 9 · recettes à étapes")
struct RecipeStepsTests {
    /// The three recipes as Forma 1.5 writes them in its preferences (keys in its order, no `drop`, no `steps`).
    static let json15 = """
    [
      {"showInMenuBar": true, "symbol": "globe", "mode": "convert", "targets": {"image": "WEBP", "video": "MP4"}, "showInShare": true,
       "id": "6F0A1E2B-0001-4F6D-9A3B-7C1E5D2A9B01", "overrides": {"preset": "web_optimized", "maxDimension": 1920, "metadata": "stripAll"},
       "name": "Web", "showInFinder": true, "destination": {"standard": {}}},
      {"showInMenuBar": true, "symbol": "envelope", "mode": "convert", "targets": {"image": "JPEG", "office": "PDFDOC"}, "showInShare": true,
       "id": "6F0A1E2B-0002-4F6D-9A3B-7C1E5D2A9B02", "overrides": {"maxDimension": 2048, "targetSizeKB": 500, "metadata": "keepEssential"},
       "name": "E-mail", "showInFinder": true, "destination": {"standard": {}}},
      {"showInMenuBar": true, "symbol": "archivebox", "mode": "convert", "targets": {"image": "HEIC"}, "showInShare": false,
       "id": "6F0A1E2B-0003-4F6D-9A3B-7C1E5D2A9B03", "overrides": {"preset": "maximum_quality", "metadata": "keepAll"},
       "name": "Archive", "showInFinder": true, "destination": {"standard": {}}}
    ]
    """

    static func decode(_ s: String) throws -> [Recipe] { try JSONDecoder().decode([Recipe].self, from: Data(s.utf8)) }

    @Test func recipesFrom15DecodeUnchanged() throws {
        let recipes = try Self.decode(Self.json15)
        #expect(recipes == Recipe.examples)
        for r in recipes {
            #expect(r.steps == nil)
            #expect(!r.isChain)
            #expect(r.drop == nil)
        }
        #expect(recipes.map(\.kinds) == [[.image, .video], [.image, .office], [.image]])
        #expect(recipes[0].detail == "Images → WebP, Vidéos → MP4 · Optimisé web · ≤ 1920 px · sans métadonnées")
        #expect(recipes[2].showInShare == false)
    }

    @Test func recipesWithoutStepsEncodeWithoutTheKey() throws {
        let data = try JSONEncoder().encode(Recipe.examples)
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.contains("steps"))
        #expect(try JSONDecoder().decode([Recipe].self, from: data) == Recipe.examples)
    }

    @Test func chainRoundTrips() throws {
        var r = Recipe(name: "Story", symbol: "iphone")
        r.steps = [RecipeStep(tool: .crop, options: ["mode": .string("aspectRatio"), "ratio": .string("9:16"), "anchor": .string("smart")]),
                   RecipeStep(tool: .compress, options: ["preset": .string("web_optimized")])]
        r.drop = DropOptions(expiry: .week)
        let back = try JSONDecoder().decode(Recipe.self, from: try JSONEncoder().encode(r))
        #expect(back == r)
        #expect(back.isChain)
        #expect(back.steps?.map(\.tool) == [.crop, .compress])
        #expect(back.summary.sendsToDrop == true)
    }

    /// A recipe written by a later Forma (unknown tool, broken step) still decodes: the preferences must not reset.
    @Test func unknownOrBrokenStepsDecode() throws {
        let json = """
        [{"id": "AAAAAAAA-0000-4000-8000-000000000005", "name": "Futur", "symbol": "star", "mode": "convert", "targets": {}, "overrides": {},
          "destination": {"standard": {}}, "showInFinder": true, "showInShare": true, "showInMenuBar": true, "steps": [{"tool": "teleport", "options": {"x": 1}}, "garbage", {"options": 3}]}]
        """
        let r = try #require(try Self.decode(json).first)
        #expect(r.steps?.count == 3)
        #expect(r.steps?.allSatisfy { $0.tool == nil } == true)
        #expect(RecipeChainRules.problem(r.steps ?? []) != nil)
        // The unknown name is kept when the recipe is saved again.
        let again = String(decoding: try JSONEncoder().encode(r), as: UTF8.self)
        #expect(again.contains("teleport"))
    }

    @Test func stepTitlesAndOverrides() {
        let convert = RecipeStep(tool: .convert, options: ["to": .string("WEBP"), "maxDimension": .int(1200), "replaceOriginals": .bool(true)])
        #expect(convert.title == "Convertir en WebP")
        #expect(convert.target == "WEBP")
        #expect(convert.overrides.maxDimension == 1200)
        #expect(convert.overrides.replaceOriginals == nil)   // a step never replaces an original
        #expect(RecipeStep(tool: .compress, options: ["preset": .string("web_optimized")]).title == "Compresser · Optimisé web")
        #expect(RecipeStep(tool: .combinePDFs).title == ToolID.combinePDFs.label)
    }

    @Test func chainRules() {
        let planche = [RecipeStep(tool: .convert, options: ["to": .string("JPEG")]), RecipeStep(tool: .imagesToPDF)]
        #expect(RecipeChainRules.problem(planche) == nil)
        #expect(RecipeChainRules.assembles(planche))
        #expect(RecipeChainRules.summary(planche, drop: true) == "Convertir en JPEG → Images en PDF → Drop")
        // The first step decides what the recipe takes.
        #expect(RecipeChainRules.kinds([RecipeStep(tool: .upscale)]) == [.image])
        #expect(Set(RecipeChainRules.kinds([RecipeStep(tool: .splitPDF)])) == ToolID.splitPDF.accepts)
        // A step that needs its window cannot be chained; an empty chain is not one.
        #expect(RecipeChainRules.problem([RecipeStep(tool: .organizePages)]) != nil)
        #expect(RecipeChainRules.problem([]) != nil)
        #expect(RecipeChainRules.problem([RecipeStep(tool: .convert, options: ["to": .string("NOPE")])]) != nil)
        #expect(!RecipeChainRules.stepTools.contains(.organizePages))
        #expect(RecipeChainRules.stepTools.contains(.combinePDFs))
    }

    @Test func chainDetailAndKinds() {
        var r = Recipe(name: "Planche")
        r.steps = [RecipeStep(tool: .convert, options: ["to": .string("JPEG")]), RecipeStep(tool: .imagesToPDF)]
        #expect(r.detail == "Convertir en JPEG → Images en PDF")
        #expect(r.kinds == [])   // Convertir takes every kind
        r.steps = [RecipeStep(tool: .splitPDF)]
        #expect(Set(r.kinds) == ToolID.splitPDF.accepts)
    }
}

@Suite("Lot 9 · recettes à étapes dans le menu du Finder")
struct RecipeStepsMenuTests {
    private func titles(_ names: [String], _ recipes: [Recipe]) -> [String] {
        var c = MenuConfig()
        c.recipes = recipes.map(\.summary)
        let urls = names.map { URL(fileURLWithPath: "/tmp/forma-tests/\($0)") }
        return MenuBuilder.build(MenuBuilder.summarize(urls), config: c, place: .items)
            .flatMap { $0.entries }.map { $0.path.joined(separator: " › ") }
    }

    @Test func chainRecipesFollowTheirFirstStep() {
        var extraits = Recipe(name: "Extraits")
        extraits.steps = [RecipeStep(tool: .splitPDF), RecipeStep(tool: .convert, options: ["to": .string("PNG")])]
        var planche = Recipe(name: "Planche")
        planche.steps = [RecipeStep(tool: .convert, options: ["to": .string("JPEG")]), RecipeStep(tool: .imagesToPDF)]
        let recipes = [extraits, planche]
        let pdf = titles(["a.pdf"], recipes)
        #expect(pdf.contains("Forma › Extraits"))
        #expect(pdf.contains("Forma › Planche"))
        let jpg = titles(["a.jpg"], recipes)
        #expect(!jpg.contains("Forma › Extraits"))
        #expect(jpg.contains("Forma › Planche"))
    }
}

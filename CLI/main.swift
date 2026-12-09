import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("gmf: \(message)\n".utf8))
    exit(1)
}

let usage = """
usage:
  gmf make --json <file|->   create a draft from {title, caption, why, slides:[{image,text,style,position}]}; prints the draft id
  gmf list                   list drafts
  gmf get <id>               print one draft as JSON
  gmf remix <id>             remake a draft's Pinterest pictures; also retries a failed remix
\(MCPCommand.usage)
"""

let args = Array(CommandLine.arguments.dropFirst())
let store = DraftStore()

do {
    switch args.first {
    case "make":
        guard args.count == 3, args[1] == "--json" else { fail(usage) }
        let data = args[2] == "-"
            ? FileHandle.standardInput.readDataToEndOfFile()
            : try Data(contentsOf: URL(fileURLWithPath: (args[2] as NSString).expandingTildeInPath))
        let req = try JSONDecoder().decode(MakeRequest.self, from: data)
        let slides = req.slides.map { Slide(imagePath: $0.image, text: $0.text, style: $0.style ?? .outline, position: $0.position ?? .middle) }
        let draft = try store.create(title: req.title, caption: req.caption ?? "", why: req.why, slides: slides)
        print(draft.id)
    case "list":
        for d in try store.list() {
            print("\(d.id)\t\(d.status.rawValue)\t\(d.slides.count) slides\t\(d.title)")
        }
    case "get":
        guard args.count == 2 else { fail(usage) }
        let draft = try store.get(args[1])
        print(String(decoding: try DraftStore.encoder.encode(draft), as: UTF8.self))
    case "remix":
        guard args.count == 2 else { fail(usage) }
        guard try store.get(args[1]).remix != nil else { print("Nothing to remix in draft \(args[1])."); break }
        try RemixJob(store: store).run(args[1])
        if let f = try store.get(args[1]).remix?.failed { fail("remix failed: \(f)") }
    case "mcp", "connect", "disconnect", "agents":
        try MCPCommand.run(args)
    default:
        fail(usage)
    }
} catch {
    fail("\(error)")
}

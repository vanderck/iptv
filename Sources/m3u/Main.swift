import Foundation

@main
struct M3UCommand {
    static func main() async {
        let status = await CLI.run()
        exit(status)
    }
}

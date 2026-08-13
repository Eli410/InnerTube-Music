import Foundation

let captureURL = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "/tmp/innertube-music-search-request.json")
let captureData = try Data(contentsOf: captureURL)
let capture = try JSONSerialization.jsonObject(with: captureData) as! [String: Any]

guard let urlString = capture["url"] as? String,
      let url = URL(string: urlString),
      let headers = capture["headers"] as? [String: String],
      let bodyBase64 = capture["body"] as? String else {
    fatalError("Invalid captured request")
}

var request = URLRequest(url: url)
request.httpMethod = capture["method"] as? String ?? "POST"
headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
request.httpBody = Data(base64Encoded: bodyBase64)

let semaphore = DispatchSemaphore(value: 0)
var exitCode: Int32 = 1
URLSession.shared.dataTask(with: request) { data, response, error in
    defer { semaphore.signal() }
    if let error {
        print("URLSession transport error: \(error)")
        return
    }
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    let responseText = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
    print("URLSession search status: \(status), response bytes: \(data?.count ?? 0)")
    if !(200...299).contains(status) { print(responseText.prefix(4_096)) }
    exitCode = (200...299).contains(status) ? 0 : 1
}.resume()
semaphore.wait()
exit(exitCode)

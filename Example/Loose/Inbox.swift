import SwiftUI

struct Inbox: View {
    @State private var selection: Int?
    var body: some View {
        NavigationSplitView {
            List(1...40, id: \.self, selection: $selection) { n in
                Label("Message \(n)", systemImage: n.isMultiple(of: 3) ? "star.fill" : "envelope")
            }
        } detail: {
            Text(selection.map { "Message \($0)" } ?? "Pick a message")
                .font(.largeTitle)
        }
    }
}

#Preview {
    Inbox()
}

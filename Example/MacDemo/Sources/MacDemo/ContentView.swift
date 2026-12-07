import SwiftUI

struct ContentView: View {
    @State private var name = ""
    @State private var count = 0
    @State private var loud = false
    @State private var size = 28.0

    var body: some View {
        VStack(spacing: 18) {
            Text(name.isEmpty ? "Hello, Mac" : "Hello, \(name)")
                .font(.system(size: size, weight: loud ? .black : .regular))
            TextField("Your name", text: $name)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 260)
            CounterView(count: $count)
            Toggle("Bold", isOn: $loud)
            Slider(value: $size, in: 14...48) { Text("Size") }
                .frame(maxWidth: 260)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct CounterView: View {
    @Binding var count: Int

    var body: some View {
        HStack(spacing: 12) {
            Button("−") { count -= 1 }
            Text("\(count)")
                .monospacedDigit()
                .frame(minWidth: 56)
                .padding(.vertical, 6)
                .background(.orange.opacity(0.2), in: .capsule)
            Button("+") { count += 1 }
        }
        .font(.title2)
        .buttonStyle(.borderedProminent)
    }
}

#Preview {
    ContentView()
}

#Preview("Counter") {
    @Previewable @State var count = 5
    CounterView(count: $count)
        .padding()
}

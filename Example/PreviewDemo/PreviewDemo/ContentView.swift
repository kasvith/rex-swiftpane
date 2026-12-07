//
//  ContentView.swift
//  PreviewDemo
//
//  Created by Kasun Vithanage on 2026-12-07.
//

import SwiftUI

struct ContentView: View {
    var body: some View {
        VStack {
            Image(systemName: "swift")
                .font(.system(size: 64))
                .foregroundStyle(.orange.gradient)
            Text("Designed in Rex")
                .font(.largeTitle.bold())
        }
        .padding()
    }
}

#Preview {
    ContentView()
}

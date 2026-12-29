import SwiftUI

/// Something went wrong that the user should know about.
struct Notice: Equatable, Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

extension View {
    func noticeAlert(_ notice: Binding<Notice?>) -> some View {
        alert(notice.wrappedValue?.title ?? "",
              isPresented: Binding(get: { notice.wrappedValue != nil }, set: { if !$0 { notice.wrappedValue = nil } }),
              presenting: notice.wrappedValue) { _ in
            Button("OK", role: .cancel) {}
        } message: { Text($0.message) }
    }
}

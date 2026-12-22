import SwiftUI
import UIKit

/// 键盘上方「完成」按钮：所有输入页共用，点它收键盘。
extension View {
    func keyboardDoneToolbar() -> some View {
        toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                                    to: nil, from: nil, for: nil)
                }
                .fontWeight(.semibold)
            }
        }
    }
}

enum Theme {
    static let accent = Color(red: 0.91, green: 0.42, blue: 0.21)      // BeefTV orange #E86C36
    static let bg = Color(red: 0.05, green: 0.05, blue: 0.06)
    static let card = Color(red: 0.11, green: 0.11, blue: 0.13)
    static let cardBorder = Color.white.opacity(0.09)
    static let muted = Color.white.opacity(0.55)
}

struct PrimaryButton: View {
    var title: String
    var icon: String? = nil
    var busy: Bool = false
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if busy { ProgressView().tint(.white) }
                else if let icon { Image(systemName: icon) }
                Text(title).fontWeight(.semibold)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 13)
            .background(Theme.accent).foregroundColor(.white)
            .cornerRadius(14)
        }
        .disabled(busy)
        .opacity(busy ? 0.7 : 1)
    }
}

struct StatusBadge: View {
    var status: GenStatus
    var progress: Int
    var body: some View {
        HStack(spacing: 4) {
            if status == .running || status == .queued {
                ProgressView().scaleEffect(0.65).tint(.white)
            }
            Text(status == .running && progress > 0 ? "生成中 \(progress)%" : status.label)
                .font(.caption2).fontWeight(.medium)
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(color.opacity(0.9)).foregroundColor(.white)
        .clipShape(Capsule())
    }
    private var color: Color {
        switch status {
        case .done: return .green
        case .failed: return .red
        case .running, .queued: return Theme.accent
        case .idle: return Color.gray
        }
    }
}

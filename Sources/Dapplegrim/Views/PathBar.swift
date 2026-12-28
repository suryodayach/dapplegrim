import SwiftUI

struct PathBar: View {
    let browser: BrowserModel

    var body: some View {
        let root = browser.root
        let parts = browser.path.dropFirst(root.count).split(separator: "/").map(String.init)
        let crumbs = HStack(spacing: 5) {
            crumb(root == BrowserModel.home ? "All files" : "SD Card", isLast: parts.isEmpty) { browser.go(root) }
                ForEach(Array(parts.enumerated()), id: \.offset) { i, part in
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                    crumb(part, isLast: i == parts.count - 1) { browser.go(root + "/" + parts[...i].joined(separator: "/")) }
                }
        }.padding(.horizontal, 4).fixedSize()
        // A path that is too long shows its end, which is where you are.
        ViewThatFits(in: .horizontal) {
            crumbs
            ScrollView(.horizontal, showsIndicators: false) { crumbs }.defaultScrollAnchor(.trailing).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func crumb(_ name: String, isLast: Bool, go: @escaping () -> Void) -> some View {
        Button(name, action: go).buttonStyle(.plain).font(.system(size: 14, weight: isLast ? .bold : .regular, design: .rounded))
            .foregroundStyle(isLast ? Color(nsColor: Brand.heading) : .secondary)
    }
}

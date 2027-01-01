import SwiftUI

extension View {
    /// A page with its name: in the bar on the phone; on Apple TV at the left of the list, as in the system's Settings.
    @ViewBuilder func page(_ title: Text, icon: String, detail: Text? = nil) -> some View {
        #if os(tvOS)
        TVSplit(icon: icon, title: title, detail: detail) { self }.background(Color(white: 0.09).ignoresSafeArea())
        #else
        navigationTitle(title)
        #endif
    }

    /// A sheet on the phone; on Apple TV a sheet is too narrow for a list, so the whole screen.
    @ViewBuilder func panel(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> some View) -> some View {
        #if os(tvOS)
        fullScreenCover(isPresented: isPresented, content: content)
        #else
        sheet(isPresented: isPresented, content: content)
        #endif
    }

    @ViewBuilder func panel<Item: Identifiable>(item: Binding<Item?>, @ViewBuilder content: @escaping (Item) -> some View) -> some View {
        #if os(tvOS)
        fullScreenCover(item: item, content: content)
        #else
        sheet(item: item, content: content)
        #endif
    }
}

/// The heading of a section; on Apple TV the plate of the focused row would cover the standard one.
struct SectionTitle: View {
    let title: Text

    var body: some View {
        #if os(tvOS)
        title.font(.system(size: 27, weight: .semibold)).foregroundStyle(.white.opacity(0.6)).textCase(nil).padding(.top, 12).padding(.bottom, 16)
        #else
        title
        #endif
    }
}

/// The explanation under a section; the standard one on Apple TV is too dark to read from a sofa.
struct SectionNote: View {
    let text: Text
    init(_ text: LocalizedStringKey) { self.text = Text(text) }

    var body: some View {
        #if os(tvOS)
        text.font(.system(size: 24)).foregroundStyle(.white.opacity(0.6)).padding(.top, 8)
        #else
        text
        #endif
    }
}

extension View {
    /// A text field as a row: on Apple TV it has a plate of its own, the one of the row would be around it.
    @ViewBuilder func fieldRow() -> some View {
        #if os(tvOS)
        font(.system(size: 29)).listRowBackground(Color.clear).listRowInsets(EdgeInsets())
        #else
        self
        #endif
    }
}

#if os(tvOS)

/// The look of the system on Apple TV: glass plates that turn white under the focus.
extension View {
    @ViewBuilder func tvGlass(_ shape: some Shape) -> some View {
        if #available(tvOS 26.0, *) {
            glassEffect(.regular.tint(.black.opacity(0.35)), in: shape)
        } else {
            background(.ultraThinMaterial, in: shape).environment(\.colorScheme, .dark)
        }
    }
}

/// A capsule with text, or a round button with an icon.
struct TVPlateStyle: ButtonStyle {
    var isRound = false
    /// Its menu is open.
    var isOn = false
    var height: CGFloat = 66
    @Environment(\.isFocused) private var isFocused
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: height * 0.42, weight: .semibold))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, isRound ? 0 : height * 0.35)
            .frame(minWidth: height, maxWidth: isRound ? height : nil, minHeight: height, maxHeight: height)
            .foregroundStyle(isFocused ? .black : .white)
            .background { if isFocused { Capsule().fill(.white) } else { Color.clear.tvGlass(Capsule()).overlay { Capsule().fill(.white.opacity(isOn ? 0.3 : 0)) } } }
            .scaleEffect(configuration.isPressed ? 1.02 : isFocused ? 1.1 : 1)
            .shadow(color: .black.opacity(isFocused ? 0.35 : 0), radius: 16, y: 8)
            .opacity(isEnabled || isOn ? 1 : 0.5)
            .animation(.easeOut(duration: 0.15), value: isFocused)
    }
}

/// A row of a menu: the plate is there only under the focus.
struct TVRowStyle: ButtonStyle {
    @Environment(\.isFocused) private var isFocused
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 29, weight: .medium))
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity, minHeight: 66, alignment: .leading)
            .foregroundStyle(isFocused ? .black : .white)
            .background(isFocused ? .white : .clear, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .opacity(isEnabled ? 1 : 0.35)
            .animation(.easeOut(duration: 0.12), value: isFocused)
    }
}

/// The layout of the system's Settings: what it is at the left, the list at the right.
struct TVSplit<Content: View>: View {
    let icon: String
    let title: Text
    var detail: Text?
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 80) {
            VStack(spacing: 28) {
                Image(systemName: icon)
                    .font(.system(size: 110, weight: .medium))
                    .frame(width: 280, height: 280)
                    .background(LinearGradient(colors: [Color(white: 0.34), Color(white: 0.18)], startPoint: .top, endPoint: .bottom),
                                in: RoundedRectangle(cornerRadius: 62, style: .continuous))
                    .contentTransition(.symbolEffect(.replace))
                title.font(.title2.bold()).multilineTextAlignment(.center).lineLimit(3)
                if let detail { detail.font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center) }
            }
            .frame(width: 620)
            // The plate of the focus is wider than its row
            content.scrollClipDisabled().frame(maxWidth: .infinity).padding(.trailing, 1)
        }
    }
}

/// A tile of the start screen: an icon with a name, all of one size.
struct TVTile: View {
    let icon: String
    let title: Text
    var detail: String?
    var tint: Color = .white
    let action: () -> Void

    var body: some View {
        Button(action: action) { TVTileLabel(icon: icon, title: title, detail: detail, tint: tint) }.buttonStyle(.card)
    }
}

struct TVTileLabel: View {
    let icon: String
    let title: Text
    var detail: String?
    var tint: Color = .white
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: icon).font(.system(size: 44, weight: .medium)).foregroundStyle(tint)
            Spacer(minLength: 0)
            title.font(.system(size: 29, weight: .semibold)).lineLimit(2)
            if let detail { Text(verbatim: detail).font(.system(size: 23)).foregroundStyle(.white.opacity(isFocused ? 0.85 : 0.6)).lineLimit(1) }
        }
        .padding(24)
        .frame(width: 340, height: 220, alignment: .leading)
        .background(Color(white: isFocused ? 0.32 : 0.17))
    }
}

/// A row of cards with a heading, scrolled sideways.
struct TVShelf<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(title).font(.system(size: 34, weight: .bold))
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 36) { content }.padding(.vertical, 20)
            }
            .scrollClipDisabled()
            .scrollIndicators(.hidden)
        }
        .focusSection()
    }
}
#endif

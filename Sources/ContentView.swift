import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct ContentView: View {
    @StateObject private var link = Me7Link()
    @StateObject private var navigation = CarouselNavigation()
    @State private var showAdapterError = false

    var body: some View {
        VStack(spacing: 0) {
            MainCarousel(link: link, navigation: navigation)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            CarouselBar(selection: navigation.visiblePage, select: navigation.select)
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .onChange(of: link.elmState) { state in
            if state == .fail && navigation.visiblePage == .connection { showAdapterError = true }
        }
        .alert("Нет связи с ELM327", isPresented: $showAdapterError) {
            Button("Закрыть", role: .cancel) {}
        } message: {
            Text(link.elmText)
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true      // keep the screen on in the car
        }
    }
}

struct MainScreen: View {
    let page: MainPage
    @ObservedObject var link: Me7Link
    @ObservedObject var navigation: CarouselNavigation
    @AppStorage("host") private var host = "192.168.0.10"
    @AppStorage("port") private var port = "35000"
    @AppStorage("proto") private var proto = "4"
    @AppStorage("init") private var initAddress = "01"
    @AppStorage("header") private var header = "8101F1"
    @AppStorage("sessions") private var sessions = "1089,1086,-"

    private func settings() -> Settings {
        var s = Settings()
        s.host = host.trimmingCharacters(in: .whitespaces)
        s.port = Int(port.trimmingCharacters(in: .whitespaces)) ?? 0
        s.proto = proto.trimmingCharacters(in: .whitespaces)
        s.initAddress = initAddress.trimmingCharacters(in: .whitespaces)
        s.header = header.trimmingCharacters(in: .whitespaces)
        s.sessions = sessions.trimmingCharacters(in: .whitespaces)
        return s
    }

    var body: some View {
        switch page {
        case .connection:
            CayenneConnectionView(link: link, makeSettings: settings)
        case .errors:
            NavigationStack(path: $navigation.errorPath) {
                ErrorsView(link: link, makeSettings: settings)
            }
        case .settings:
            NavigationStack {
                Form {
                    Section {
                        StatusBox(state: link.elmState, text: link.elmText)
                            .accessibilityElement(children: .combine)
                        field("IP-адрес", $host, keyboard: .numbersAndPunctuation)
                        field("Порт", $port, keyboard: .numberPad)
                    } header: {
                        Label("Адаптер ELM327", systemImage: "wifi")
                    }
                    Section {
                        field("Протокол ELM", $proto, keyboard: .numberPad)
                        field("Адрес блока", $initAddress)
                        field("Заголовок KWP", $header)
                        field("Сессии", $sessions, keyboard: .numbersAndPunctuation)
                    } header: {
                        Label("Блок двигателя", systemImage: "cpu")
                    }
                    DtcReferenceSection()
                }
                .scrollDismissesKeyboard(.interactively)
                .navigationTitle("Настройки")
                .navigationBarTitleDisplayMode(.inline)
            }
        }
    }

    private func field(_ title: String, _ value: Binding<String>, keyboard: UIKeyboardType = .asciiCapable) -> some View {
        HStack {
            Text(title)
            Spacer(minLength: 12)
            TextField(title, text: value)
                .multilineTextAlignment(.trailing)
                .font(.body.monospacedDigit())
                .keyboardType(keyboard)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
        }
    }
}

private struct DtcReferenceSection: View {
    @ObservedObject private var reference = DtcReference.shared
    @State private var choosing = false
    @State private var failed = false

    var body: some View {
        Section {
            LabeledContent("Кодов с описанием", value: String(reference.count))
            Button("Добавить справочник") { choosing = true }
                .fileImporter(isPresented: $choosing, allowedContentTypes: [.json]) { result in
                    do { try reference.install(result.get()) }
                    catch { failed = true }
                }
                .alert("Не удалось открыть справочник", isPresented: $failed) {
                    Button("Закрыть", role: .cancel) {}
                } message: {
                    Text("Выбери файл CayenneDTC-RU.json. Действующий справочник сохранён.")
                }
        } header: {
            Label("Расшифровка ошибок", systemImage: "book.closed")
        } footer: {
            Text("Описания доступны без интернета. Дополнительный файл можно подключить из приложения «Файлы».")
        }
    }
}

/// Clear connection states with a compact icon, tinted background, and wrapped diagnostic text.
struct StatusBox: View {
    let state: LinkState
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .bold))
                .frame(width: 22, height: 22)
                .padding(7)
                .background(color.opacity(0.15), in: Circle())
            Text(text)
                .font(.system(size: 13, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundColor(color)
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.09), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(color.opacity(0.18), lineWidth: 1))
    }

    private var symbol: String {
        switch state {
        case .ok: return "checkmark"
        case .fail: return "exclamationmark"
        case .busy: return "ellipsis"
        case .idle: return "circle"
        }
    }

    private var color: Color {
        switch state {
        case .ok: return Color(red: 0.12, green: 0.62, blue: 0.34)
        case .fail: return Color(red: 0.82, green: 0.20, blue: 0.20)
        case .busy: return Color(red: 0.88, green: 0.55, blue: 0.08)
        case .idle: return Color.secondary
        }
    }
}

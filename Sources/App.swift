import SwiftUI
import UIKit

private let mint = Color(red:0.36,green:0.95,blue:0.78)
private let night = Color(red:0.032,green:0.05,blue:0.083)
private let slate = Color(red:0.082,green:0.111,blue:0.155)
private let quiet = Color(red:0.66,green:0.72,blue:0.80)

@main
struct MEDLogApp: App {
    @StateObject private var model = Session()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            Console().environmentObject(model).preferredColorScheme(.dark)
                .onChange(of:phase) { value in
                    if value == .background && (model.online || model.connecting) {
                        model.disconnect("Пауза в фоне. Подключитесь снова.")
                    }
                }
        }
    }
}

private struct Tile: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(16).frame(maxWidth:.infinity,alignment:.leading)
            .background(slate, in:RoundedRectangle(cornerRadius:20,style:.continuous))
            .overlay(RoundedRectangle(cornerRadius:20).stroke(.white.opacity(0.055)))
    }
}

private struct Command: View {
    let title: String
    let icon: String
    var color: Color = mint
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        Button(action:action) {
            Label(title,systemImage:icon)
                .font(.headline).frame(maxWidth:.infinity,minHeight:52)
                .background(color,in:RoundedRectangle(cornerRadius:16,style:.continuous))
                .foregroundColor(night)
        }.buttonStyle(.plain).opacity(enabled ? 1 : 0.4)
    }
}

private struct Console: View {
    @EnvironmentObject var s: Session
    @State private var page = 0
    @State private var showChannels = false

    var body: some View {
        VStack(spacing:0) {
            HStack(alignment:.center) {
                Image(systemName:"waveform.path.ecg").font(.title2.bold()).foregroundColor(mint)
                Text("MED9").font(.title2.weight(.black)) + Text(" Log").font(.title2.weight(.regular))
                Spacer()
                if s.recording {
                    Label("\(s.samples)",systemImage:"record.circle.fill")
                        .foregroundColor(.red).monospacedDigit().font(.subheadline.bold())
                }
                Button { page = 3 } label: {
                    HStack(spacing:7) {
                        Circle().fill(s.online ? mint : (s.connecting ? .orange : quiet)).frame(width:8,height:8)
                        Text(s.online ? "7E8" : "Wi-Fi").font(.caption.bold()).foregroundColor(.white)
                    }.padding(.horizontal,12).padding(.vertical,9).background(slate,in:Capsule())
                }.accessibilityLabel("Подключение")
            }.padding(.horizontal,18).padding(.vertical,12)
            Divider()
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    if page == 0 { Dashboard(choose:{ showChannels = true }) }
                    if page == 1 { Diagnostics() }
                    if page == 2 { FilesView() }
                    if page == 3 { ConnectionView() }
                }.padding(16).frame(maxWidth:.infinity,alignment:.leading)
            }.id(page).scrollDismissesKeyboard(.interactively)
            if page == 0 && s.online {
                Command(title:s.recording ? "Остановить · \(s.samples)" : "Записать CSV",
                        icon:s.recording ? "stop.fill" : "record.circle",
                        color:s.recording ? .orange : mint) {
                    if s.recording { s.finish() } else { s.startLog() }
                }.disabled(s.busy || s.active.isEmpty).padding(.horizontal,16).padding(.bottom,10)
            }
            Divider()
            HStack(spacing:0) {
                tab(0,"Приборы","gauge.medium")
                tab(1,"Ошибки","exclamationmark.triangle")
                tab(2,"Логи","doc.text")
                tab(3,"Связь","wifi")
            }.padding(.top,6).background(night)
        }.background(night.ignoresSafeArea()).tint(mint)
            .sheet(isPresented:$showChannels) { Channels() }
    }

    private func tab(_ index:Int,_ name:String,_ image:String) -> some View {
        Button { page = index } label: {
            VStack(spacing:4) {
                Image(systemName:image).font(.system(size:19,weight:.semibold)).frame(height:24)
                Text(name).font(.caption2.weight(.semibold))
            }.foregroundColor(page == index ? mint : quiet)
                .frame(maxWidth:.infinity,minHeight:50).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

private struct Dashboard: View {
    @EnvironmentObject var s: Session
    let choose: () -> Void
    var body: some View {
        if !s.online {
            ConnectionView()
        } else {
            HStack {
                Text("Опрос · \(s.active.count) каналов").foregroundColor(quiet)
                Spacer()
                Button(action:choose) { Label("Каналы",systemImage:"slider.horizontal.3") }
                    .disabled(s.recording || s.busy)
            }.font(.subheadline.weight(.medium))
            if s.busy { Text("Чтение ошибок · опрос приостановлен").foregroundColor(.orange) }
            if s.active.contains(.rpm) {
                VStack(alignment:.leading,spacing:6) {
                    HStack(alignment:.firstTextBaseline) {
                        Text(s.latest[.rpm].map { Sensor.rpm.formatted($0) } ?? "—")
                            .font(.system(size:56,weight:.bold,design:.rounded)).monospacedDigit()
                        Text("об/мин").foregroundColor(quiet)
                        Spacer()
                        if s.period > 0 {
                            Text(String(format:"%.2f с",s.period))
                                .font(.caption.monospacedDigit()).foregroundColor(quiet)
                                .accessibilityLabel("Длительность цикла опроса")
                        }
                    }
                    RPMTrace(values:s.history).frame(height:68).accessibilityHidden(true)
                    HStack { Text("0"); Spacer(); Text("2"); Spacer(); Text("4"); Spacer(); Text("6"); Spacer(); Text("8 тыс.") }
                        .font(.caption2.monospacedDigit()).foregroundColor(quiet)
                    GeometryReader { g in
                        ZStack(alignment:.leading) {
                            Capsule().fill(.white.opacity(0.1))
                            Capsule().fill(mint).frame(width:g.size.width * min(1,CGFloat(s.latest[.rpm] ?? 0)/8000))
                        }
                    }.frame(height:5)
                }.modifier(Tile())
            }
            if s.active.isEmpty { Text("Выберите каналы для записи.").foregroundColor(quiet) }
            if !s.missing.isEmpty { Text(s.missing).font(.footnote).foregroundColor(.orange) }
            LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:10) {
                ForEach(s.active.filter { $0 != .rpm }) { p in
                    VStack(alignment:.leading,spacing:10) {
                        Text(p.meta.name).font(.footnote).foregroundColor(quiet).lineLimit(1).minimumScaleFactor(0.72)
                        HStack(alignment:.firstTextBaseline,spacing:5) {
                            Text(s.latest[p].map(p.formatted) ?? "—")
                                .font(.system(size:28,weight:.bold,design:.rounded)).monospacedDigit()
                            Text(p.meta.unit).font(.caption).foregroundColor(mint)
                        }.lineLimit(1).minimumScaleFactor(0.65)
                    }.modifier(Tile())
                }
            }
            if !s.logText.isEmpty { Text(s.logText).foregroundColor(mint).font(.footnote) }
        }
    }
}

private struct RPMTrace: View {
    let values: [Double]
    var body: some View {
        Canvas { context,size in
            var grid = Path()
            for row in 0...4 {
                let y = CGFloat(row) * size.height / 4
                grid.move(to:CGPoint(x:0,y:y))
                grid.addLine(to:CGPoint(x:size.width,y:y))
            }
            context.stroke(grid,with:.color(.white.opacity(0.09)),lineWidth:1)
            guard !values.isEmpty else {return}
            var line = Path()
            let ceiling = max(8000.0,values.max() ?? 0)
            for (i,v) in values.enumerated() {
                let point = CGPoint(x:CGFloat(60-values.count+i)*size.width/59,y:size.height*(1-CGFloat(v/ceiling)))
                if i == 0 { line.move(to:point) } else { line.addLine(to:point) }
            }
            context.stroke(line,with:.color(mint),lineWidth:2.5)
            line.addLine(to:CGPoint(x:size.width,y:size.height))
            line.addLine(to:CGPoint(x:CGFloat(60-values.count)*size.width/59,y:size.height))
            line.closeSubpath()
            context.fill(line,with:.linearGradient(Gradient(colors:[mint.opacity(0.32),mint.opacity(0.01)]),
                                                    startPoint:.zero,endPoint:CGPoint(x:0,y:size.height)))
        }
    }
}

private struct ConnectionView: View {
    @EnvironmentObject var s: Session
    @AppStorage("ip") private var ip = "192.168.0.10"
    @AppStorage("port") private var port = "35000"
    @FocusState private var editing: Bool
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            Text("BOSCH   /   MED9.1").font(.caption.bold()).tracking(1.7).foregroundColor(mint)
            Text(s.online ? "Двигатель на связи" : "Подключение").font(.title.bold())
            HStack(spacing:0) {
                node("iphone","iPhone",true)
                line(!s.adapter.isEmpty)
                node("wifi","ELM327",!s.adapter.isEmpty)
                line(s.online)
                node("cpu","Двигатель",s.online)
            }.padding(.vertical,12)
            HStack {
                if s.connecting {ProgressView().tint(mint)}
                Text(s.state).font(.subheadline).foregroundColor(quiet).fixedSize(horizontal:false,vertical:true)
            }
            if !s.adapter.isEmpty { Text(s.adapter).font(.footnote.monospaced()).foregroundColor(mint) }
            if s.online { Text("CAN 500 кбит/с  ·  \(s.address) → 7E8").font(.footnote.monospaced()) }
        }.modifier(Tile())
        if !s.online {
            VStack(alignment:.leading,spacing:12) {
                Text("ELM327 по Wi-Fi").font(.headline)
                HStack {
                    field("IP-адрес",$ip,.numbersAndPunctuation)
                    field("Порт",$port,.numberPad).frame(width:95)
                }.disabled(s.connecting)
                Text("Включите зажигание, выберите сеть адаптера в настройках iPhone и разрешите доступ к локальной сети.").foregroundColor(quiet).font(.footnote)
            }.modifier(Tile())
        }
        if s.online || s.connecting {
            Command(title:s.online ? "Отключить" : "Отменить",icon:"power",color:.orange) { s.disconnect() }
        } else {
            Command(title:"Подключиться",icon:"wifi") { editing = false; s.connect(host:ip,port:port) }
        }
        if !s.logText.isEmpty { Text(s.logText).font(.footnote).foregroundColor(mint) }
        Text("OBD-II   /   ISO 15765-4   /   11 бит").font(.caption.monospaced()).foregroundColor(quiet)
    }
    private func field(_ label:String,_ value:Binding<String>,_ keyboard:UIKeyboardType) -> some View {
        VStack(alignment:.leading,spacing:6) {
            Text(label).font(.caption).foregroundColor(quiet)
            TextField(label,text:value).keyboardType(keyboard).focused($editing)
                .font(.body.monospacedDigit()).padding(12).background(night,in:RoundedRectangle(cornerRadius:12))
        }
    }
    private func node(_ symbol:String,_ text:String,_ on:Bool) -> some View {
        VStack(spacing:8) {
            Image(systemName:symbol).font(.title2).frame(width:50,height:50).background((on ? mint : quiet).opacity(0.10),in:Circle())
            Text(text).font(.caption2.bold())
        }.foregroundColor(on ? mint : quiet).frame(minWidth:62)
    }
    private func line(_ active:Bool) -> some View {
        Rectangle().fill(active ? mint : quiet.opacity(0.24)).frame(height:2).offset(y:-10)
    }
}

private struct Channels: View {
    @EnvironmentObject var s: Session
    @Environment(\.dismiss) var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(s.available) { p in
                        Button { s.choose(p) } label: {
                            HStack {
                                Image(systemName:s.chosen.contains(p) ? "checkmark.circle.fill":"circle")
                                    .foregroundColor(s.chosen.contains(p) ? mint:quiet)
                                Text(p.meta.name).foregroundColor(.white)
                                Spacer()
                                Text(p.meta.unit).foregroundColor(quiet).font(.footnote)
                                Text(hex(p.id)).font(.caption.monospaced()).foregroundColor(mint)
                            }.contentShape(Rectangle())
                        }
                    }
                } footer: {
                    Text("Только поддерживаемые PID двигателя. Чем меньше каналов, тем короче цикл опроса.")
                }
            }.navigationTitle("Каналы · \(s.active.count)")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Готово") {dismiss()} }
                .onChange(of:s.online) { if !$0 {dismiss()} }
        }.tint(mint)
    }
}

private struct Diagnostics: View {
    @EnvironmentObject var s: Session
    var body: some View {
        Text("Ошибки двигателя").font(.title.bold())
        if !s.online {Text("Подключитесь на вкладке «Связь».").foregroundColor(quiet)}
        if s.recording {Text("Завершите запись CSV перед проверкой.").foregroundColor(.orange)}
        Command(title:s.busy ? "Чтение…" : "Проверить ошибки",icon:"stethoscope") {s.scan()}
            .disabled(!s.online || s.busy || s.recording)
        if let date = s.reportTime {
            Text("Проверка · " + date.formatted(date:.abbreviated,time:.standard)).font(.footnote).foregroundColor(quiet)
        }
        if let mil = s.lamp {
            Label(mil ? "Check Engine включён" : "Check Engine выключен",systemImage:"engine.combustion")
                .font(.subheadline.bold()).foregroundColor(mil ? .orange:mint)
        }
        ForEach(s.reports) { r in
            VStack(alignment:.leading,spacing:10) {
                HStack {
                    Text(r.mode.name).font(.headline)
                    Spacer()
                    Text("OBD " + hex(r.mode.id)).font(.caption.monospaced()).foregroundColor(quiet)
                }
                if let text = r.problem {
                    Text(text).font(.subheadline).foregroundColor(.orange)
                } else if r.codes.isEmpty {
                    Label("Ошибок нет",systemImage:"checkmark.circle").foregroundColor(mint)
                } else {
                    ForEach(Array(r.codes.enumerated()),id:\.offset) { _,code in
                        Divider()
                        Text(code).font(.title3.monospaced().bold()).foregroundColor(.orange)
                        Text(Codes.label(code)).font(.subheadline)
                    }
                }
            }.modifier(Tile())
        }.textSelection(.enabled)
        Text("Стандартные коды OBD-II. Некоторые ЭБУ не поддерживают постоянные ошибки (0A).").font(.footnote).foregroundColor(quiet)
    }
}

private struct FilesView: View {
    @EnvironmentObject var s: Session
    var body: some View {
        Text("Логи").font(.title.bold())
        if s.recording { Label("Идёт запись · \(s.samples)",systemImage:"record.circle").foregroundColor(.orange) }
        if !s.logText.isEmpty { Text(s.logText).foregroundColor(mint) }
        if s.logs.isEmpty {
            VStack(alignment:.leading,spacing:12) {
                Image(systemName:"doc.text").font(.largeTitle).foregroundColor(mint)
                Text("Нет завершённых записей").font(.headline)
                Text("После подключения выберите каналы в «Приборах» и нажмите «Записать CSV».").foregroundColor(quiet)
            }.modifier(Tile())
        }
        ForEach(s.logs,id:\.self) { url in
            ShareLink(item:url) {
                HStack {
                    Image(systemName:"waveform.path.ecg").font(.title2)
                    VStack(alignment:.leading,spacing:4) {
                        Text(url.lastPathComponent).font(.footnote.monospaced()).foregroundColor(.white)
                        Text("Поделиться CSV").font(.footnote)
                    }
                    Spacer()
                    Image(systemName:"square.and.arrow.up")
                }.modifier(Tile())
            }
        }
        Text("Файлы → На iPhone → MED9 Log. Время в CSV указано в UTC. Пустое поле означает пропуск ответа. При уходе в фон запись завершается.")
            .font(.footnote).foregroundColor(quiet)
    }
}

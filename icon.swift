// Draws the app icon: swift icon.swift <out.png>
import SwiftUI
struct Cup: Shape {
    func path(in r: CGRect) -> Path {
        var bowl = Path()
        bowl.move(to: CGPoint(x: 290, y: 340))
        bowl.addLine(to: CGPoint(x: 670, y: 340))
        bowl.addCurve(to: CGPoint(x: 540, y: 620), control1: CGPoint(x: 670, y: 500), control2: CGPoint(x: 630, y: 620))
        bowl.addLine(to: CGPoint(x: 420, y: 620))
        bowl.addCurve(to: CGPoint(x: 290, y: 340), control1: CGPoint(x: 330, y: 620), control2: CGPoint(x: 290, y: 500))
        bowl.closeSubpath()
        let body = bowl.union(bowl.strokedPath(StrokeStyle(lineWidth: 36, lineJoin: .round)))
        let handle = Path(ellipseIn: CGRect(x: 600, y: 375, width: 165, height: 150)).strokedPath(StrokeStyle(lineWidth: 44))
        let saucer = Path(roundedRect: CGRect(x: 250, y: 680, width: 460, height: 48), cornerRadius: 24)
        return body.union(handle).union(saucer)
    }
}

struct Icon: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 185, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 1, green: 0.85, blue: 0.45), Color(red: 1, green: 0.63, blue: 0.18)], startPoint: .top, endPoint: .bottom))
                .frame(width: 824, height: 824).shadow(color: .black.opacity(0.3), radius: 20, y: 10)
            Cup().fill(Color(red: 0.13, green: 0.12, blue: 0.16)).frame(width: 1024, height: 1024)
        }.frame(width: 1024, height: 1024)
    }
}
MainActor.assumeIsolated {
    let r = ImageRenderer(content: Icon())
    try! NSBitmapImageRep(cgImage: r.cgImage!).representation(using: .png, properties: [:])!
        .write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
}

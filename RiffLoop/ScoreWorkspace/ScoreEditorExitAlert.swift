import SwiftUI

extension View {
    func scoreEditorExitAlert(isPresented: Binding<Bool>, discard: @escaping () -> Void) -> some View {
        alert("退出编辑？", isPresented: isPresented) {
            Button("继续编辑", role: .cancel) { }
            Button("放弃更改", role: .destructive, action: discard)
        } message: {
            Text("还有未保存的更改。")
        }
    }
}

import PhotosUI
import SwiftUI

/// What the widget opens: camera first (or the text box, for "Describe"), one
/// line of context, send. Analysis happens after this closes, so you can leave
/// the app the moment you tap "Log it"; a notification confirms it.
struct CaptureView: View {
    let mode: CaptureMode
    let close: () -> Void

    @State private var image: UIImage?
    @State private var note = ""
    @State private var showCamera = false
    @State private var libraryItem: PhotosPickerItem?
    @State private var sent = false
    @State private var started = false
    @FocusState private var noteFocused: Bool

    private var trimmedNote: String { note.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSend: Bool { !sent && (image != nil || !trimmedNote.isEmpty) }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                photoArea

                TextField(image == nil ? "What did you eat? Portions help: \"2 eggs, toast, butter\""
                                       : "Anything the photo doesn't show: weight, sauce, oil…",
                          text: $note, axis: .vertical)
                    .lineLimit(2...6)
                    .focused($noteFocused)
                    .submitLabel(.send)
                    .onSubmit(send)
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: 16).fill(Color.white.opacity(0.07)))

                Spacer(minLength: 0)

                Button(action: send) {
                    HStack(spacing: 8) {
                        Image(systemName: sent ? "checkmark" : "sparkles")
                        Text(sent ? "Sent — close whenever" : "Log it")
                    }
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(RoundedRectangle(cornerRadius: 16).fill(canSend || sent ? Color.white : Color.white.opacity(0.2)))
                    .foregroundStyle(Palette.darkBase)
                }
                .disabled(!canSend)

                Text("Estimated in the background and added to today. You'll get a notification when it's in.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(20)
            .background(Palette.darkBase.ignoresSafeArea())
            .navigationTitle(mode == .photo ? "Snap a meal" : "Describe a meal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", action: close)
                }
            }
        }
        .preferredColorScheme(.dark)
        .sensoryFeedback(.success, trigger: sent) { _, isSent in isSent }
        .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.6), trigger: image) { _, new in new != nil }
        .fullScreenCover(isPresented: $showCamera, onDismiss: { focusNoteSoon() }) {
            CameraPicker(image: $image).ignoresSafeArea()
        }
        .onChange(of: libraryItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self), let picked = UIImage(data: data) {
                    image = picked
                    focusNoteSoon()
                }
                libraryItem = nil
            }
        }
        .onAppear {
            guard !started else { return }
            started = true
            Notifier.requestPermission()
            if mode == .photo && CameraPicker.isAvailable {
                showCamera = true
            } else {
                focusNoteSoon()
            }
        }
    }

    @ViewBuilder
    private var photoArea: some View {
        if let image {
            ZStack(alignment: .topTrailing) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity)
                    .frame(height: 240)
                    .clipShape(RoundedRectangle(cornerRadius: 20))
                HStack(spacing: 8) {
                    if CameraPicker.isAvailable {
                        circleButton("camera.rotate") { showCamera = true }
                    }
                    circleButton("xmark") { self.image = nil }
                }
                .padding(10)
            }
        } else {
            HStack(spacing: 12) {
                if CameraPicker.isAvailable {
                    Button { showCamera = true } label: {
                        tile("camera.fill", "Camera")
                    }
                }
                PhotosPicker(selection: $libraryItem, matching: .images) {
                    tile("photo.on.rectangle", "Library")
                }
            }
            .foregroundStyle(.white)
        }
    }

    private func tile(_ symbol: String, _ title: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.title2)
            Text(title).font(.subheadline.weight(.medium))
        }
        .frame(maxWidth: .infinity)
        .frame(height: 96)
        .background(RoundedRectangle(cornerRadius: 18).fill(Color.white.opacity(0.07)))
    }

    private func circleButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 34, height: 34)
                .background(Circle().fill(.black.opacity(0.6)))
                .foregroundStyle(.white)
        }
    }

    private func focusNoteSoon() {
        // Focus has to wait for the camera sheet to finish leaving.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { noteFocused = true }
    }

    private func send() {
        guard canSend else { return }
        let description = trimmedNote.isEmpty ? "Analyze the food in this image." : trimmedNote
        MealProcessor.shared.submit(description: description, image: image)
        sent = true
        noteFocused = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { close() }
    }
}

struct CameraPicker: UIViewControllerRepresentable {
    static var isAvailable: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

    @Binding var image: UIImage?
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor
    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let picked = info[.originalImage] as? UIImage { parent.image = picked }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}

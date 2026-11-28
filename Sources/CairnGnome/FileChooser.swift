import CAdw
import CairnCore
import Foundation

/// GTK's folder and file chooser, used directly. adwaita-swift's folderImporter
/// and fileImporter free the chosen file before reading its path (g_file_peek_path
/// then g_object_unref), which crashed or returned nothing, and they drop folders
/// that have no local path, such as a NAS share picked in the sidebar. Here the
/// path is copied before the file is released, and a network address becomes its
/// gvfs mount path (GvfsPath).
@MainActor
enum FileChooser {
    final class Request {
        let done: @MainActor (URL) -> Void
        init(_ done: @escaping @MainActor (URL) -> Void) { self.done = done }
    }

    static func chooseFolder(title: String, accept: String, initial: URL?, done: @escaping @MainActor (URL) -> Void) {
        show(folder: true, title: title, accept: accept, initial: initial, done: done)
    }

    static func chooseFile(title: String, accept: String, initial: URL?, done: @escaping @MainActor (URL) -> Void) {
        show(folder: false, title: title, accept: accept, initial: initial, done: done)
    }

    private static func show(folder: Bool, title: String, accept: String, initial: URL?, done: @escaping @MainActor (URL) -> Void) {
        let dialog = gtk_file_dialog_new()
        gtk_file_dialog_set_title(dialog, title)
        gtk_file_dialog_set_accept_label(dialog, accept)
        if let initial, FileManager.default.fileExists(atPath: initial.path) {
            let file = g_file_new_for_path(initial.path)
            gtk_file_dialog_set_initial_folder(dialog, file)
            g_object_unref(UnsafeMutableRawPointer(file))
        }
        var window: UnsafeMutablePointer<GtkWindow>?
        if let list = gtk_window_list_toplevels() {
            window = list.pointee.data?.assumingMemoryBound(to: GtkWindow.self)
            g_list_free(list)
        }
        let request = Unmanaged.passRetained(Request(done)).toOpaque()
        typealias Finish = @convention(c) (UnsafeMutablePointer<GObject>?, OpaquePointer?, UnsafeMutableRawPointer?) -> Void
        let finishFolder: Finish = { source, result, data in
            let file = gtk_file_dialog_select_folder_finish(OpaquePointer(source), result, nil)
            FileChooser.finish(file, data)
            g_object_unref(source)
        }
        let finishFile: Finish = { source, result, data in
            let file = gtk_file_dialog_open_finish(OpaquePointer(source), result, nil)
            FileChooser.finish(file, data)
            g_object_unref(source)
        }
        // The dialog is released in the callback, once GTK is done with it.
        if folder {
            gtk_file_dialog_select_folder(dialog, window, nil, unsafeBitCast(finishFolder, to: GAsyncReadyCallback.self), request)
        } else {
            gtk_file_dialog_open(dialog, window, nil, unsafeBitCast(finishFile, to: GAsyncReadyCallback.self), request)
        }
    }

    /// Takes the request back, reads the chosen path (copied, then the file is
    /// released), and reports it. Cancelling reports nothing.
    nonisolated static func finish(_ file: OpaquePointer?, _ data: UnsafeMutableRawPointer?) {
        guard let data else { return }
        let request = Unmanaged<Request>.fromOpaque(data).takeRetainedValue()
        guard let file else { return }
        var path: String?
        if let p = g_file_get_path(file) {
            path = String(cString: p)
            g_free(p)
        } else if let u = g_file_get_uri(file) {
            path = GvfsPath.local(forURI: String(cString: u))
            g_free(u)
        }
        g_object_unref(UnsafeMutableRawPointer(file))
        guard var path else { return }
        // A NAS share picked in the sidebar comes through gvfs; use the faster
        // kernel mount of the same share when there is one.
        if let mounts = try? String(contentsOfFile: "/proc/mounts", encoding: .utf8) {
            path = GvfsPath.preferKernelMount(path, mounts: mounts)
        }
        let url = URL(fileURLWithPath: path)
        MainActor.assumeIsolated { request.done(url) }
    }
}

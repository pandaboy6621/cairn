import Foundation
import Testing
@testable import CairnCore

/// Network addresses to gvfs mount paths. Made-up servers.
@Suite struct GvfsPathTests {
    @Test func smbSharesAndFolders() {
        #expect(GvfsPath.local(forURI: "smb://nas.local/home/Backups/Cairn", uid: 1000)
                == "/run/user/1000/gvfs/smb-share:server=nas.local,share=home/Backups/Cairn")
        #expect(GvfsPath.local(forURI: "smb://NAS.local/Home/My%20Stuff", uid: 1000)
                == "/run/user/1000/gvfs/smb-share:server=nas.local,share=home/My Stuff")
        #expect(GvfsPath.local(forURI: "smb://alex@nas.local/home", uid: 1000)
                == "/run/user/1000/gvfs/smb-share:server=nas.local,share=home,user=alex")
        #expect(GvfsPath.local(forURI: "smb://nas.local", uid: 1000) == nil)
    }

    @Test func otherSchemes() {
        #expect(GvfsPath.local(forURI: "sftp://files.example/srv/backups", uid: 1000)
                == "/run/user/1000/gvfs/sftp:host=files.example/srv/backups")
        #expect(GvfsPath.local(forURI: "file:///home/someone/Backups", uid: 1000) == "/home/someone/Backups")
        #expect(GvfsPath.local(forURI: "mtp://phone/", uid: 1000) == nil)
    }

    @Test func roundTripsWithGvfsShare() {
        let path = GvfsPath.local(forURI: "smb://nas.local/home/Backups", uid: 1000)!
        #expect(SyncFolder.gvfsShare(path) == "smb://nas.local/home")
    }
}

@Suite struct NetworkFolderNameTests {
    @Test func readableNames() {
        #expect(BackupFolder.displayPath(URL(fileURLWithPath: "/run/user/1000/gvfs/smb-share:server=nas.local,share=home/Backups/Cairn"))
                == "home/Backups/Cairn on nas.local")
        #expect(BackupFolder.displayPath(URL(fileURLWithPath: "/run/user/1000/gvfs/smb-share:server=nas.local,share=home"))
                == "home on nas.local")
        #expect(BackupFolder.displayPath(URL(fileURLWithPath: "/run/user/1000/gvfs/sftp:host=files.example/srv"))
                == "srv on files.example")
        #expect(BackupFolder.displayPath(URL(fileURLWithPath: "/mnt/backups")) == "/mnt/backups")
    }
}

@Suite struct KernelMountTests {
    static let mounts = """
    /dev/nvme0n1p2 / ext4 rw,relatime 0 0
    systemd-1 /mnt/nas-home autofs rw,relatime 0 0
    //nas.local/home /mnt/nas-home cifs rw,relatime,vers=3.0 0 0
    """

    @Test func usesTheKernelMountOfTheSameShare() {
        #expect(GvfsPath.preferKernelMount("/run/user/1000/gvfs/smb-share:server=nas.local,share=home/Backups/Cairn", mounts: Self.mounts)
                == "/mnt/nas-home/Backups/Cairn")
        #expect(GvfsPath.preferKernelMount("/run/user/1000/gvfs/smb-share:server=nas.local,share=home", mounts: Self.mounts)
                == "/mnt/nas-home")
        // Another share, or no gvfs at all: unchanged.
        #expect(GvfsPath.preferKernelMount("/run/user/1000/gvfs/smb-share:server=nas.local,share=media/x", mounts: Self.mounts)
                == "/run/user/1000/gvfs/smb-share:server=nas.local,share=media/x")
        #expect(GvfsPath.preferKernelMount("/home/someone/Backups", mounts: Self.mounts) == "/home/someone/Backups")
    }
}

@Suite struct KernelMountNameTests {
    @Test func namesFoldersInKernelMounts() {
        let mounts = "//nas.local/home /mnt/nas-home cifs rw 0 0\n/dev/sda1 / ext4 rw 0 0\n"
        #expect(BackupFolder.mountedShareName("/mnt/nas-home/Backups/Cairn", mounts: mounts) == "home/Backups/Cairn on nas.local")
        #expect(BackupFolder.mountedShareName("/mnt/nas-home", mounts: mounts) == "home on nas.local")
        #expect(BackupFolder.mountedShareName("/mnt/nas-homework", mounts: mounts) == nil)
        #expect(BackupFolder.mountedShareName("/home/someone", mounts: mounts) == nil)
    }
}

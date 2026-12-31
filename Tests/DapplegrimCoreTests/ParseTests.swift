import XCTest
@testable import DapplegrimCore

final class ParseTests: XCTestCase {
    func testDevices() {
        let d = Parse.devices("""
        * daemon started successfully
        List of devices attached
        emulator-5554          device product:x model:Pixel_9 device:y transport_id:2
        ABC123\tunauthorized usb:1-1
        XYZ offline
        """)
        XCTAssertEqual(d.map(\.serial), ["emulator-5554", "ABC123", "XYZ"])
        XCTAssertEqual(d.map(\.state), [.ready, .unauthorized, .offline])
        XCTAssertEqual(d[0].name, "Pixel 9")
    }

    func testListingKeepsSpacesInNames() {
        let f = Parse.stat("81b0 12 1700000000 /sdcard/a  b.txt\n41f8 3452 1700000000 /sdcard//DCIM\nbad\n")
        XCTAssertEqual(f.map(\.path), ["/sdcard/a  b.txt", "/sdcard/DCIM"])
        XCTAssertEqual(f.map(\.isDirectory), [false, true])
        XCTAssertEqual(f[0].size, 12)
    }

    func testQuote() { XCTAssertEqual(Parse.quote("it's $HOME"), "'it'\\''s $HOME'") }

    /// Feeds hostile names through a real shell, which must hand them back unchanged.
    func testQuoteSurvivesARealShell() throws {
        for name in ["x'\u{301};echo hacked;'\u{301}.jpg", "'", "a\r\n'\u{200D}b", "$(id)`id`\\", "it's"] {
            let p = Process(), out = Pipe()
            p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = ["-c", "printf %s " + Parse.quote(name)]; p.standardOutput = out
            try p.run()
            let back = out.fileHandleForReading.readDataToEndOfFile()
            XCTAssertEqual(back, Data(name.utf8), name)
        }
    }

    func testNamesAreCheckedByScalar() {
        for bad in ["a/\u{301}b", "a\r\nb", "a\n\u{301}"] { XCTAssertFalse(Parse.isValidName(bad)) }
    }

    func testListingHandlesCarriageReturnsAndCutOffOutput() {
        let good = "81b0 1 1 /d/Icon\r\n81b0 2 1 /d/b\nEND 0\n"
        XCTAssertEqual(Parse.listing(good)?.files.map(\.name), ["Icon\r", "b"])
        XCTAssertNil(Parse.listing("81b0 1 1 /d/a\n81b0 2 1 /d/hal"))
    }

    func testWirelessSerialWithSpace() {
        let d = Parse.devices("adb-X (2)._adb-tls-connect._tcp\tdevice product:p model:Pixel_9 transport_id:4")
        XCTAssertEqual(d.map(\.serial), ["adb-X (2)._adb-tls-connect._tcp"]); XCTAssertEqual(d.first?.state, .ready); XCTAssertEqual(d.first?.name, "Pixel 9")
    }

    func testProgress() {
        XCTAssertEqual(Parse.progress("\r[  4%] /a\r[ 42%] /a: 10%"), 0.42)
        XCTAssertNil(Parse.progress("[  ?] /a"))
    }

    func testPackageNames() {
        XCTAssertTrue(Parse.isPackageName("com.example.my_app2"))
        for bad in ["", "app", "com.a;rm", "com.a b", "com..a", "$(x).y"] { XCTAssertFalse(Parse.isPackageName(bad), bad) }
    }

    func testApps() throws {
        let out = """
        package:com.example.notes
        package:org.sample.game\r
        package:bad name
        END 0
          Package [com.android.system] (697b14c):
            versionName=15
            lastUpdateTime=2026-07-19 00:39:17
          Package [org.sample.game] (655709d):
            versionName=0.1.0
            flags=[ DEBUGGABLE HAS_CODE ]
              firstInstallTime=2026-12-01 08:00:00
            lastUpdateTime=2026-12-29 11:53:36
          Package [com.example.notes] (1a2b3c4):
            versionName=null
        Hidden system packages:
          Package [org.sample.game] (0000000):
            versionName=0.0.1
        """
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let apps = try XCTUnwrap(Parse.apps(out, timeZone: utc))
        XCTAssertEqual(apps, [PhoneApp(package: "com.example.notes"),
                              PhoneApp(package: "org.sample.game", version: "0.1.0", updated: Date(timeIntervalSince1970: 1_798_545_216))])
        // The phone says which zone its clock is in, by name or failing that by how far it is ahead.
        let india = PhoneApp(package: "org.sample.game", version: "0.1.0", updated: Date(timeIntervalSince1970: 1_798_545_216 - 19800))
        XCTAssertEqual(Parse.apps("ZONE Asia/Kolkata +0530\n" + out, timeZone: utc)?.last, india)
        XCTAssertEqual(Parse.apps("ZONE  +0530\n" + out, timeZone: utc)?.last, india)
        XCTAssertEqual(Parse.apps("ZONE Not/AZone\n" + out, timeZone: utc)?.last?.updated, Date(timeIntervalSince1970: 1_798_545_216))
        XCTAssertEqual(Parse.apps("END 0\n"), [])
        XCTAssertNil(Parse.apps("package:com.example.notes\n"), "the phone went away part-way")
    }

    func testErrorsInPlainWords() {
        XCTAssertEqual(Parse.plain("adb: error: failed to copy 'a' to '/sdcard/a': remote write failed: No space left on device"), "The phone is out of space.")
        XCTAssertEqual(Parse.plain("adb: device 'ZY22' not found"), "The phone isn’t connected any more.")
        XCTAssertEqual(Parse.plain("Failure [INSTALL_FAILED_VERSION_DOWNGRADE: Downgrade detected]"), "A newer version of this app is already on the phone.")
        XCTAssertEqual(Parse.plain("Failure [DELETE_FAILED_INTERNAL_ERROR]"), "The phone couldn’t uninstall this app. It may already be gone.")
        XCTAssertEqual(Parse.plain("Failed"), "The phone refused.")
        // What goes wrong on the Mac is not the phone's doing.
        XCTAssertEqual(Parse.plain("adb: error: cannot write '/Users/me/Downloads/a.mp4': No space left on device"), "Your Mac is out of space.")
        XCTAssertEqual(Parse.plain("adb: error: cannot stat '/Users/me/gone.txt': No such file or directory"), "The file isn’t on your Mac any more.")
        XCTAssertEqual(Parse.plain("adb: error: failed to stat remote object '/sdcard/gone.txt': No such file or directory"), "It isn’t on the phone any more. Refresh to see what is.")
        XCTAssertEqual(Parse.plain("something nobody has seen before"), "something nobody has seen before")
        XCTAssertEqual(ADB.error(CommandResult(status: 1, output: Data(), stderr: "[ 10%] /sdcard/a\nmv: /sdcard/Android/x: Permission denied\n")), .failed("Android doesn’t let a computer do that here."))
    }

    func testLastCrashOfAnApp() {
        let log = """
        --------- beginning of crash
        12-31 16:00:00.000  3000  3000 E AndroidRuntime: FATAL EXCEPTION: main
        12-31 16:00:00.000  3000  3000 E AndroidRuntime: Process: com.example.notes, PID: 3000
        12-31 16:00:00.000  3000  3000 E AndroidRuntime: java.lang.IllegalStateException: first
        12-31 16:30:35.531  1635  1805 F libc    : Fatal signal 6 (SIGABRT), code -1 (SI_QUEUE) in tid 1805 (render), pid 1635 (sample.game)
        12-31 16:30:38.226  3292  3292 F DEBUG   : *** *** *** *** *** *** *** *** *** *** *** *** *** *** *** ***
        12-31 16:30:38.226  3292  3292 F DEBUG   : pid: 1635, tid: 1805, name: render  >>> org.sample.game <<<
        12-31 16:30:55.683  3939  3939 E AndroidRuntime: FATAL EXCEPTION: main
        12-31 16:30:38.227  3292  3292 F DEBUG   :       #00 pc 000000000005b6d4  /apex/com.android.runtime/lib64/bionic/libc.so (abort+168)
        12-31 16:30:55.683  3939  3939 E AndroidRuntime: Process: com.example.notes, PID: 3939\r
        12-31 16:30:55.683  3939  3939 E AndroidRuntime: java.lang.IllegalStateException: second
        12-31 16:30:55.683  3939  3939 E AndroidRuntime: \tat com.example.notes.Main.onCreate(Main.kt:12)
        12-31 16:31:00.000  4100  4120 E AndroidRuntime: FATAL EXCEPTION: worker
        12-31 16:31:00.000  4100  4120 E AndroidRuntime: Process: com.example.notes.pro:sync, PID: 4100
        """
        // The newest of two, with the lines another crash wrote in between left out.
        XCTAssertEqual(Parse.lastCrash(log, package: "com.example.notes"), """
        12-31 16:30:55.683  3939  3939 E AndroidRuntime: FATAL EXCEPTION: main
        12-31 16:30:55.683  3939  3939 E AndroidRuntime: Process: com.example.notes, PID: 3939
        12-31 16:30:55.683  3939  3939 E AndroidRuntime: java.lang.IllegalStateException: second
        12-31 16:30:55.683  3939  3939 E AndroidRuntime: \tat com.example.notes.Main.onCreate(Main.kt:12)
        """)
        // A crash in the app's own code is written by a helper, and names the app between arrows.
        XCTAssertEqual(Parse.lastCrash(log, package: "org.sample.game")?.split(separator: "\n").count, 3)
        XCTAssertTrue(Parse.lastCrash(log, package: "org.sample.game")?.hasSuffix("(abort+168)") == true)
        // One of an app's other processes counts. An app whose name only starts the same doesn't.
        XCTAssertEqual(Parse.lastCrash(log, package: "com.example.notes.pro")?.split(separator: "\n").count, 2)
        XCTAssertNil(Parse.lastCrash(log, package: "com.example"))
        XCTAssertNil(Parse.lastCrash("", package: "com.example.notes"))
    }

    func testUniqueName() {
        let taken: Set = ["a.jpg", "a 2.jpg", "dir"]
        XCTAssertEqual(Parse.uniqueName("a.jpg", taken: taken.contains), "a 3.jpg")
        XCTAssertEqual(Parse.uniqueName("dir", taken: taken.contains), "dir 2")
        XCTAssertEqual(Parse.uniqueName("b", taken: taken.contains), "b")
    }

    func testUnfinishedUploadNames() {
        let id = UUID()
        XCTAssertTrue(ADB.isPartial(ADB.partialPath(in: "/sdcard/Download", id: id)))
        XCTAssertTrue(ADB.isPartial("/sdcard/Download/.droidferry-\(id.uuidString).part"))
        XCTAssertFalse(ADB.isPartial("/sdcard/Download/photo.part"))
        XCTAssertFalse(ADB.isPartial("/sdcard/Download/.dapplegrim-.part"))
    }
}

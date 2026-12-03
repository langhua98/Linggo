import SwiftUI
import SwiftData
import UserNotifications
import LinggoCore

@main
struct LinggoApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    let container: ModelContainer = {
        let schema = Schema([VocabEntry.self, ReviewCard.self, ReadingProgress.self, ShelfBook.self, UserDeck.self])
        do {
            return try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema))
        } catch {
            // 数据库损坏也要能打开 App（退回内存库，并提示），而不是闪退
            print("ModelContainer failed: \(error)")
            return try! ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        }
    }()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(AppSettings.shared)
                .environmentObject(AppRouter.shared)
                .environmentObject(BookStore.shared)
                .environmentObject(ReadingPlayer.shared)
                .environmentObject(TranslationService.shared)
                .environmentObject(WordAudio.shared)
        }
        .modelContainer(container)
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        AppData.shared.warmUp()
        return true
    }

    // 内存吃紧：先放掉本地语音模型（约 330 MB），用到时再加载
    func applicationDidReceiveMemoryWarning(_ application: UIApplication) {
        Task { await LocalKokoro.shared.unload() }
    }

    // 前台时也显示复习提醒
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    // 点通知 → 打开「背单词」页
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await MainActor.run { AppRouter.shared.tab = .study }
    }
}

/// 页面导航状态：当前标签页、正在阅读的书
@MainActor
final class AppRouter: ObservableObject {
    static let shared = AppRouter()

    enum Tab: Hashable { case library, study, vocab, settings }

    @Published var tab: Tab = .library
    /// 非空 = 全屏打开阅读器
    @Published var reading: ReaderSession?
    @Published var toast: String?

    func show(_ message: String) {
        toast = message
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.3))
            if self.toast == message { self.toast = nil }
        }
    }
}

/// 一次打开的书：书目 + 解析好的文档
struct ReaderSession: Identifiable {
    let book: BookMeta
    let document: ReaderDocument
    var id: String { book.url }
}

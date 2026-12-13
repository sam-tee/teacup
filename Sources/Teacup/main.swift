import TeaKit
import TeaUtils
import TeaWM

// Teacup.app: the window manager and the utilities in one process.
TeaApp.main(.teacup) { [WMModule(), UtilsModule()] }

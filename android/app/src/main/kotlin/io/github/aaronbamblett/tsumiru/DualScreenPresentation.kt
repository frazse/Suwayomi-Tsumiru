package io.github.aaronbamblett.tsumiru

import android.animation.Animator
import android.animation.AnimatorListenerAdapter
import android.animation.ValueAnimator
import android.app.Activity
import android.app.Presentation
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ImageDecoder
import android.graphics.Outline
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.hardware.display.DisplayManager
import android.os.BatteryManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.text.TextUtils
import android.text.format.DateFormat
import android.util.LruCache
import android.util.TypedValue
import android.view.Display
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.ViewGroup
import android.view.ViewOutlineProvider
import android.view.WindowManager
import android.view.animation.PathInterpolator
import android.widget.BaseAdapter
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ListView
import android.widget.ScrollView
import android.widget.TextView
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.Date
import java.util.concurrent.Executors
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

enum class DualScreenMode {
    LIBRARY,
    DETAILS,
    READER,
    WEBTOON_SPLIT
}

data class NormalizedPanelRect(
    val left: Float,
    val top: Float,
    val right: Float,
    val bottom: Float
)

data class DualScreenReaderState(
    val imagePath: String? = null,
    val pageIndex: Int = 0,
    val pageCount: Int = 0,
    val panelIndex: Int = 0,
    val panels: List<NormalizedPanelRect> = emptyList(),
    val guidedEnabled: Boolean = false,
    val panelSource: String? = null,
    val backgroundColor: Int = Color.BLACK,
    val accentColor: Int = 0xFF7C7BFF.toInt(),
    val cropRect: Rect? = null
)

data class SpotlightEntry(
    val mangaId: Int,
    val title: String,
    val subtitle: String,
    val genres: List<String>,
    val description: String,
    val coverPath: String?,
    val resumeChapterId: Int?,
    val resumeLabel: String,
    val isHighlighted: Boolean
)

data class RecentHistoryEntry(
    val mangaId: Int,
    val chapterId: Int,
    val mangaTitle: String,
    val chapterName: String,
    val progressLabel: String,
    val unreadCount: Int = 0,
    val progressFraction: Float = 0f,
    val coverPath: String? = null
)

data class FreshUpdateEntry(
    val mangaId: Int,
    val chapterId: Int?,
    val mangaTitle: String,
    val unreadCount: Int,
    val updatedLabel: String,
    val coverPath: String? = null
)

data class DownloadQueueSummary(
    val isRunning: Boolean,
    val currentMangaTitle: String,
    val currentChapterName: String,
    val chapterProgress: Float,
    val overallProgress: Float,
    val completedCount: Int,
    val totalCount: Int,
    val remainingCount: Int
)

data class DualScreenCatchUpContext(
    val summaryLabel: String,
    val statusLabel: String,
    val lastReadLabel: String,
    val latestDropLabel: String,
    val authorLabel: String,
    val categoryNames: List<String>,
    val allGenres: List<String>,
    val fullDescription: String,
    val chaptersLoading: Boolean,
    val chapters: List<DualScreenChapterItem>,
    val newChapterIds: Set<Int>
)

data class DualScreenLibraryState(
    val totalManga: Int = 0,
    val readTodayCount: Int = 0,
    val isUpdating: Boolean = false,
    val updateProgressLabel: String = "",
    val spotlight: SpotlightEntry? = null,
    val freshUpdates: List<FreshUpdateEntry> = emptyList(),
    val recentItems: List<RecentHistoryEntry> = emptyList(),
    val downloadSummary: DownloadQueueSummary? = null,
    val catchUpContext: DualScreenCatchUpContext? = null,
    val showGamepadPrompts: Boolean = true,
    val backgroundColor: Int = 0xFF10121C.toInt(),
    val surfaceColor: Int = 0xFF1A1D2D.toInt(),
    val textColor: Int = Color.WHITE,
    val accentColor: Int = 0xFF7C7BFF.toInt()
)

data class DualScreenChapterItem(
    val id: Int,
    val name: String,
    val scanlator: String?,
    val releaseDate: String? = null,
    val isRead: Boolean,
    val isBookmarked: Boolean,
    val isDownloaded: Boolean,
    val isOnDevice: Boolean = false,
    val lastPageRead: Int,
    val pageCount: Int,
    val isCurrent: Boolean
)

data class DualScreenDetailsState(
    val mangaId: Int = 0,
    val mangaTitle: String = "",
    val totalCount: Int = 0,
    val unreadCount: Int = 0,
    val resumeChapterId: Int? = null,
    val resumeLabel: String? = null,
    val filterMode: String = "all", // "all", "unread", "downloaded"
    val offlineEnabled: Boolean = false,
    val canDownload: Boolean = true,
    val showGamepadPrompts: Boolean = true,
    val chapters: List<DualScreenChapterItem> = emptyList(),
    val backgroundColor: Int = 0xFF10121C.toInt(),
    val surfaceColor: Int = 0xFF1A1D2D.toInt(),
    val textColor: Int = Color.WHITE,
    val accentColor: Int = 0xFF7C7BFF.toInt()
)

class DualScreenManager(
    private val activity: Activity,
    private val channel: MethodChannel
) : MethodChannel.MethodCallHandler, DisplayManager.DisplayListener {

    private val displayManager =
        activity.getSystemService(Context.DISPLAY_SERVICE) as DisplayManager
    private val mainHandler = Handler(Looper.getMainLooper())
    private val decodeExecutor = Executors.newSingleThreadExecutor()
    private val bitmapCache = object : LruCache<String, Bitmap>(4) {
        override fun entryRemoved(
            evicted: Boolean,
            key: String?,
            oldValue: Bitmap?,
            newValue: Bitmap?
        ) {
            // Keep bitmaps alive while the view may reference them; GC reclaims pixel memory on API 26+.
        }
    }

    private var presentation: ReaderDualScreenPresentation? = null
    private var wantActive: Boolean = false
    private var activityInForeground: Boolean = true
    private var currentMode: DualScreenMode = DualScreenMode.LIBRARY
    private var latestReaderState = DualScreenReaderState()
    private var latestWebtoonState = WebtoonSplitState()
    private var latestLibraryState = DualScreenLibraryState()
    private var latestDetailsState = DualScreenDetailsState()

    init {
        displayManager.registerDisplayListener(this, mainHandler)
    }

    fun findSecondaryDisplay(): Display? {
        val presentationDisplays =
            displayManager.getDisplays(DisplayManager.DISPLAY_CATEGORY_PRESENTATION)
        if (presentationDisplays.isNotEmpty()) {
            return presentationDisplays.firstOrNull { it.state != Display.STATE_OFF }
                ?: presentationDisplays[0]
        }
        return displayManager.displays.firstOrNull {
            it.displayId != Display.DEFAULT_DISPLAY && it.state != Display.STATE_OFF
        } ?: displayManager.displays.firstOrNull {
            it.displayId != Display.DEFAULT_DISPLAY
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "isAvailable" -> {
                result.success(findSecondaryDisplay() != null)
            }
            "activate" -> {
                wantActive = true
                val shown = ensurePresentationShown()
                result.success(shown)
            }
            "deactivate" -> {
                wantActive = false
                dismissPresentation()
                result.success(null)
            }
            "updateLibraryState" -> {
                val totalManga = call.argument<Int>("totalManga") ?: 0
                val readTodayCount = call.argument<Int>("readTodayCount") ?: 0
                val isUpdating = call.argument<Boolean>("isUpdating") ?: false
                val updateProgressLabel = call.argument<String>("updateProgressLabel") ?: ""
                val bg = (call.argument<Number>("backgroundColor")?.toLong() ?: 0xFF10121CL).toInt()
                val surface = (call.argument<Number>("surfaceColor")?.toLong() ?: 0xFF1A1D2DL).toInt()
                val text = (call.argument<Number>("textColor")?.toLong() ?: 0xFFFFFFFFL).toInt()
                val accent = (call.argument<Number>("accentColor")?.toLong() ?: 0xFF7C7BFFL).toInt()

                val rawSpotlight = call.argument<Map<String, Any?>>("spotlight")
                val spotlight = rawSpotlight?.let { m ->
                    val mangaId = (m["mangaId"] as? Number)?.toInt() ?: return@let null
                    val title = (m["title"] as? String) ?: ""
                    val subtitle = (m["subtitle"] as? String) ?: ""
                    val rawGenres = (m["genres"] as? List<*>) ?: emptyList<Any?>()
                    val genres = rawGenres.mapNotNull { it as? String }
                    val description = (m["description"] as? String) ?: ""
                    val coverPath = m["coverPath"] as? String
                    val resumeChapterId = (m["resumeChapterId"] as? Number)?.toInt()
                    val resumeLabel = (m["resumeLabel"] as? String) ?: "Open"
                    val isHighlighted = (m["isHighlighted"] as? Boolean) ?: false
                    SpotlightEntry(
                        mangaId = mangaId,
                        title = title,
                        subtitle = subtitle,
                        genres = genres,
                        description = description,
                        coverPath = coverPath,
                        resumeChapterId = resumeChapterId,
                        resumeLabel = resumeLabel,
                        isHighlighted = isHighlighted
                    )
                }

                val rawFresh = call.argument<List<Map<String, Any?>>>("freshUpdates") ?: emptyList()
                val freshUpdates = rawFresh.mapNotNull { m ->
                    val mangaId = (m["mangaId"] as? Number)?.toInt() ?: return@mapNotNull null
                    val chapterId = (m["chapterId"] as? Number)?.toInt()
                    val mangaTitle = (m["mangaTitle"] as? String) ?: ""
                    val unreadCount = (m["unreadCount"] as? Number)?.toInt() ?: 0
                    val updatedLabel = (m["updatedLabel"] as? String) ?: ""
                    val coverPath = m["coverPath"] as? String
                    FreshUpdateEntry(mangaId, chapterId, mangaTitle, unreadCount, updatedLabel, coverPath)
                }

                val rawRecent = call.argument<List<Map<String, Any?>>>("recentItems") ?: emptyList()
                val recentItems = rawRecent.mapNotNull { m ->
                    val mangaId = (m["mangaId"] as? Number)?.toInt() ?: return@mapNotNull null
                    val chapterId = (m["chapterId"] as? Number)?.toInt() ?: return@mapNotNull null
                    val mangaTitle = (m["mangaTitle"] as? String) ?: ""
                    val chapterName = (m["chapterName"] as? String) ?: ""
                    val progressLabel = (m["progressLabel"] as? String) ?: ""
                    val unreadCount = (m["unreadCount"] as? Number)?.toInt() ?: 0
                    val progressFraction = (m["progressFraction"] as? Number)?.toFloat() ?: 0f
                    val coverPath = m["coverPath"] as? String
                    RecentHistoryEntry(
                        mangaId = mangaId,
                        chapterId = chapterId,
                        mangaTitle = mangaTitle,
                        chapterName = chapterName,
                        progressLabel = progressLabel,
                        unreadCount = unreadCount,
                        progressFraction = progressFraction,
                        coverPath = coverPath
                    )
                }

                val rawDownload = call.argument<Map<String, Any?>>("downloadSummary")
                val downloadSummary = rawDownload?.let { m ->
                    DownloadQueueSummary(
                        isRunning = (m["isRunning"] as? Boolean) ?: false,
                        currentMangaTitle = (m["currentMangaTitle"] as? String) ?: "",
                        currentChapterName = (m["currentChapterName"] as? String) ?: "",
                        chapterProgress = ((m["chapterProgress"] as? Number)?.toFloat() ?: 0f).coerceIn(0f, 1f),
                        overallProgress = ((m["overallProgress"] as? Number)?.toFloat() ?: 0f).coerceIn(0f, 1f),
                        completedCount = (m["completedCount"] as? Number)?.toInt() ?: 0,
                        totalCount = (m["totalCount"] as? Number)?.toInt() ?: 0,
                        remainingCount = (m["remainingCount"] as? Number)?.toInt() ?: 0
                    )
                }

                val rawCatchUp = call.argument<Map<String, Any?>>("catchUpContext")
                val catchUpContext = rawCatchUp?.let { m ->
                    val rawCats = (m["categoryNames"] as? List<*>) ?: emptyList<Any?>()
                    val rawGenres = (m["allGenres"] as? List<*>) ?: emptyList<Any?>()
                    val rawChaps = (m["chapters"] as? List<*>) ?: emptyList<Any?>()
                    val rawNewIds = (m["newChapterIds"] as? List<*>) ?: emptyList<Any?>()
                    DualScreenCatchUpContext(
                        summaryLabel = (m["summaryLabel"] as? String) ?: "",
                        statusLabel = (m["statusLabel"] as? String) ?: "",
                        lastReadLabel = (m["lastReadLabel"] as? String) ?: "",
                        latestDropLabel = (m["latestDropLabel"] as? String) ?: "",
                        authorLabel = (m["authorLabel"] as? String) ?: "",
                        categoryNames = rawCats.mapNotNull { it as? String },
                        allGenres = rawGenres.mapNotNull { it as? String },
                        fullDescription = (m["fullDescription"] as? String) ?: "",
                        chaptersLoading = (m["chaptersLoading"] as? Boolean) ?: false,
                        chapters = rawChaps.mapNotNull { raw ->
                            val c = raw as? Map<*, *> ?: return@mapNotNull null
                            val id = (c["id"] as? Number)?.toInt() ?: return@mapNotNull null
                            DualScreenChapterItem(
                                id = id,
                                name = (c["name"] as? String) ?: "",
                                scanlator = c["scanlator"] as? String,
                                releaseDate = c["releaseDate"] as? String,
                                isRead = (c["isRead"] as? Boolean) ?: false,
                                isBookmarked = (c["isBookmarked"] as? Boolean) ?: false,
                                isDownloaded = (c["isDownloaded"] as? Boolean) ?: false,
                                isOnDevice = (c["isOnDevice"] as? Boolean) ?: false,
                                lastPageRead = (c["lastPageRead"] as? Number)?.toInt() ?: 0,
                                pageCount = (c["pageCount"] as? Number)?.toInt() ?: 0,
                                isCurrent = (c["isCurrent"] as? Boolean) ?: false
                            )
                        },
                        newChapterIds = rawNewIds.mapNotNull { (it as? Number)?.toInt() }.toSet()
                    )
                }

                val showGamepadPrompts = call.argument<Boolean>("showGamepadPrompts") ?: true
                val nextLibraryState = DualScreenLibraryState(
                    totalManga = totalManga,
                    readTodayCount = readTodayCount,
                    isUpdating = isUpdating,
                    updateProgressLabel = updateProgressLabel,
                    spotlight = spotlight,
                    freshUpdates = freshUpdates,
                    recentItems = recentItems,
                    downloadSummary = downloadSummary,
                    catchUpContext = catchUpContext,
                    showGamepadPrompts = showGamepadPrompts,
                    backgroundColor = bg,
                    surfaceColor = surface,
                    textColor = text,
                    accentColor = accent
                )
                val switchMode = call.argument<Boolean>("activateMode") ?: true
                val modeChanged = switchMode && currentMode != DualScreenMode.LIBRARY
                val stateChanged = nextLibraryState != latestLibraryState
                latestLibraryState = nextLibraryState
                if (switchMode) {
                    currentMode = DualScreenMode.LIBRARY
                }
                if (wantActive && (stateChanged || modeChanged || presentation?.isShowing != true)) {
                    ensurePresentationShown()
                    if (stateChanged) presentation?.updateLibraryState(latestLibraryState)
                    if (switchMode) presentation?.setMode(currentMode)
                }
                result.success(null)
            }
            "updateDetailsState" -> {
                val mangaId = call.argument<Int>("mangaId") ?: 0
                val mangaTitle = call.argument<String>("mangaTitle") ?: ""
                val totalCount = call.argument<Int>("totalCount") ?: 0
                val unreadCount = call.argument<Int>("unreadCount") ?: 0
                val resumeChapterId = call.argument<Int>("resumeChapterId")
                val resumeLabel = call.argument<String>("resumeLabel")
                val filterMode = call.argument<String>("filterMode") ?: "all"
                val offlineEnabled = call.argument<Boolean>("offlineEnabled") ?: false
                val canDownload = call.argument<Boolean>("canDownload") ?: true
                val showGamepadPrompts = call.argument<Boolean>("showGamepadPrompts") ?: true
                val bg = (call.argument<Number>("backgroundColor")?.toLong() ?: 0xFF10121CL).toInt()
                val surface = (call.argument<Number>("surfaceColor")?.toLong() ?: 0xFF1A1D2DL).toInt()
                val text = (call.argument<Number>("textColor")?.toLong() ?: 0xFFFFFFFFL).toInt()
                val accent = (call.argument<Number>("accentColor")?.toLong() ?: 0xFF7C7BFFL).toInt()

                val rawChapters = call.argument<List<Map<String, Any?>>>("chapters") ?: emptyList()
                val chapters = rawChapters.mapNotNull { m ->
                    val id = (m["id"] as? Number)?.toInt() ?: return@mapNotNull null
                    val name = (m["name"] as? String) ?: ""
                    val scanlator = m["scanlator"] as? String
                    val isRead = (m["isRead"] as? Boolean) ?: false
                    val isBookmarked = (m["isBookmarked"] as? Boolean) ?: false
                    val isDownloaded = (m["isDownloaded"] as? Boolean) ?: false
                    val isOnDevice = (m["isOnDevice"] as? Boolean) ?: false
                    val lastPageRead = (m["lastPageRead"] as? Number)?.toInt() ?: 0
                    val pageCount = (m["pageCount"] as? Number)?.toInt() ?: 0
                    val isCurrent = (m["isCurrent"] as? Boolean) ?: false
                    DualScreenChapterItem(
                        id = id,
                        name = name,
                        scanlator = scanlator,
                        releaseDate = m["releaseDate"] as? String,
                        isRead = isRead,
                        isBookmarked = isBookmarked,
                        isDownloaded = isDownloaded,
                        isOnDevice = isOnDevice,
                        lastPageRead = lastPageRead,
                        pageCount = pageCount,
                        isCurrent = isCurrent
                    )
                }

                val nextDetailsState = DualScreenDetailsState(
                    mangaId = mangaId,
                    mangaTitle = mangaTitle,
                    totalCount = totalCount,
                    unreadCount = unreadCount,
                    resumeChapterId = resumeChapterId,
                    resumeLabel = resumeLabel,
                    filterMode = filterMode,
                    offlineEnabled = offlineEnabled,
                    canDownload = canDownload,
                    showGamepadPrompts = showGamepadPrompts,
                    chapters = chapters,
                    backgroundColor = bg,
                    surfaceColor = surface,
                    textColor = text,
                    accentColor = accent
                )
                val switchMode = call.argument<Boolean>("activateMode") ?: true
                val stateChanged = nextDetailsState != latestDetailsState
                val modeChanged = switchMode && currentMode != DualScreenMode.DETAILS
                latestDetailsState = nextDetailsState
                if (switchMode) {
                    currentMode = DualScreenMode.DETAILS
                }
                if (wantActive && (stateChanged || modeChanged || presentation?.isShowing != true)) {
                    ensurePresentationShown()
                    if (stateChanged) presentation?.updateDetailsState(latestDetailsState)
                    if (switchMode) presentation?.setMode(currentMode)
                }
                result.success(null)
            }
            "setMode" -> {
                val modeStr = call.argument<String>("mode") ?: "library"
                currentMode = when (modeStr) {
                    "reader" -> DualScreenMode.READER
                    "webtoonSplit" -> DualScreenMode.WEBTOON_SPLIT
                    "details" -> DualScreenMode.DETAILS
                    else -> DualScreenMode.LIBRARY
                }
                if (wantActive) {
                    ensurePresentationShown()
                    presentation?.setMode(currentMode)
                    if (currentMode == DualScreenMode.READER) {
                        loadBitmapIfNeeded(latestReaderState)
                    }
                }
                result.success(null)
            }
            "updateWebtoonSplit" -> {
                if (currentMode == DualScreenMode.WEBTOON_SPLIT) {
                    val pages = call.argument<List<Map<String, Any>>>("pages").orEmpty().mapNotNull { page ->
                        val path = page["path"] as? String ?: return@mapNotNull null
                        val crop = (page["crop"] as? List<*>)?.mapNotNull { (it as? Number)?.toInt() }
                        WebtoonSplitPage(
                            path,
                            if (crop?.size == 4) Rect(crop[0], crop[1], crop[2], crop[3]) else null,
                        )
                    }
                    latestWebtoonState = WebtoonSplitState(
                        fraction = call.argument<Number>("fraction")?.toFloat() ?: 0f,
                        pages = pages,
                        backgroundColor = call.argument<Number>("backgroundColor")?.toInt() ?: Color.BLACK,
                    )
                    presentation?.updateWebtoonState(latestWebtoonState)
                }
                result.success(null)
            }
            "updateState" -> {
                val imagePath = call.argument<String>("imagePath")
                val pageIndex = call.argument<Int>("pageIndex") ?: 0
                val pageCount = call.argument<Int>("pageCount") ?: 0
                val panelIndex = call.argument<Int>("panelIndex") ?: 0
                val guidedEnabled = call.argument<Boolean>("guidedEnabled") ?: false
                val panelSource = call.argument<String>("panelSource")
                val bg = (call.argument<Number>("backgroundColor")?.toLong() ?: 0xFF000000L).toInt()
                val accent = (call.argument<Number>("accentColor")?.toLong() ?: 0xFF7C7BFFL).toInt()

                val rawPanels = call.argument<List<Map<String, Any>>>("panels") ?: emptyList()
                val panels = rawPanels.mapNotNull { m ->
                    val l = (m["left"] as? Number)?.toFloat() ?: return@mapNotNull null
                    val t = (m["top"] as? Number)?.toFloat() ?: return@mapNotNull null
                    val r = (m["right"] as? Number)?.toFloat() ?: return@mapNotNull null
                    val b = (m["bottom"] as? Number)?.toFloat() ?: return@mapNotNull null
                    NormalizedPanelRect(l, t, r, b)
                }

                val rawCrop = call.argument<Map<String, Any>>("cropRect")
                val cropRect = if (rawCrop != null) {
                    val l = (rawCrop["left"] as? Number)?.toInt() ?: 0
                    val t = (rawCrop["top"] as? Number)?.toInt() ?: 0
                    val r = (rawCrop["right"] as? Number)?.toInt() ?: 0
                    val b = (rawCrop["bottom"] as? Number)?.toInt() ?: 0
                    if (r > l && b > t) Rect(l, t, r, b) else null
                } else {
                    null
                }

                val nextReaderState = DualScreenReaderState(
                    imagePath = imagePath,
                    pageIndex = pageIndex,
                    pageCount = pageCount,
                    panelIndex = panelIndex,
                    panels = panels,
                    guidedEnabled = guidedEnabled,
                    panelSource = panelSource,
                    backgroundColor = bg,
                    accentColor = accent,
                    cropRect = cropRect
                )
                val stateChanged = nextReaderState != latestReaderState
                val modeChanged = currentMode != DualScreenMode.READER
                latestReaderState = nextReaderState
                currentMode = DualScreenMode.READER

                if (wantActive && (stateChanged || modeChanged || presentation?.isShowing != true)) {
                    ensurePresentationShown()
                    if (stateChanged) presentation?.updateReaderState(latestReaderState)
                    presentation?.setMode(currentMode)
                    loadBitmapIfNeeded(latestReaderState)
                }
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun ensurePresentationShown(): Boolean {
        if (!activityInForeground) {
            dismissPresentation()
            return false
        }
        val display = findSecondaryDisplay() ?: run {
            dismissPresentation()
            return false
        }
        val current = presentation
        if (current != null && current.display.displayId == display.displayId && current.isShowing) {
            return true
        }
        dismissPresentation()
        return try {
            val next = ReaderDualScreenPresentation(
                outerContext = activity,
                display = display,
                onWebtoonGesture = { phase, value ->
                    if (currentMode == DualScreenMode.WEBTOON_SPLIT) {
                        channel.invokeMethod("onWebtoonGesture", mapOf("phase" to phase, "value" to value))
                    }
                },
                onPanelTapped = { index ->
                    mainHandler.post {
                        channel.invokeMethod("onPanelTapped", mapOf("panelIndex" to index))
                    }
                },
                onNavigate = { direction ->
                    mainHandler.post {
                        channel.invokeMethod("onNavigate", mapOf("direction" to direction))
                    }
                },
                onToggleGuided = {
                    mainHandler.post {
                        channel.invokeMethod("onToggleGuided", emptyMap<String, Any>())
                    }
                },
                onOpenChapter = { mangaId, chapterId ->
                    mainHandler.post {
                        channel.invokeMethod(
                            "onOpenChapter",
                            mapOf("mangaId" to mangaId, "chapterId" to chapterId)
                        )
                    }
                },
                onOpenRandomManga = {
                    mainHandler.post {
                        channel.invokeMethod("onOpenRandomManga", emptyMap<String, Any>())
                    }
                },
                onOpenManga = { mangaId ->
                    mainHandler.post {
                        channel.invokeMethod("onOpenManga", mapOf("mangaId" to mangaId))
                    }
                },
                onTriggerLibraryUpdate = {
                    mainHandler.post {
                        channel.invokeMethod("onTriggerLibraryUpdate", emptyMap<String, Any>())
                    }
                },
                onToggleDownloads = {
                    mainHandler.post {
                        channel.invokeMethod("onToggleDownloads", emptyMap<String, Any>())
                    }
                },
                onOpenDownloads = {
                    mainHandler.post {
                        channel.invokeMethod("onOpenDownloads", emptyMap<String, Any>())
                    }
                },
                onDetailsFilterChanged = { filterMode ->
                    mainHandler.post {
                        channel.invokeMethod(
                            "onDetailsFilterChanged",
                            mapOf("filterMode" to filterMode)
                        )
                    }
                },
                onDetailsToggleSort = {
                    mainHandler.post {
                        channel.invokeMethod("onDetailsToggleSort", emptyMap<String, Any>())
                    }
                },
                onDetailsChapterAction = { mangaId, action, chapterIds ->
                    mainHandler.post {
                        channel.invokeMethod(
                            "onDetailsChapterAction",
                            mapOf(
                                "mangaId" to mangaId,
                                "action" to action,
                                "chapterIds" to chapterIds
                            )
                        )
                    }
                }
            )
            next.show()
            next.updateLibraryState(latestLibraryState)
            next.updateDetailsState(latestDetailsState)
            next.updateReaderState(latestReaderState)
            next.updateWebtoonState(latestWebtoonState)
            next.setMode(currentMode)
            presentation = next
            if (currentMode == DualScreenMode.READER) {
                loadBitmapIfNeeded(latestReaderState)
            }
            true
        } catch (_: Throwable) {
            presentation = null
            false
        }
    }

    private fun dismissPresentation() {
        try {
            presentation?.dismiss()
        } catch (_: Throwable) {
        } finally {
            presentation = null
        }
    }

    private fun cacheKeyFor(state: DualScreenReaderState): String? {
        val path = state.imagePath ?: return null
        val crop = state.cropRect
        return if (crop == null) path else "$path#${crop.left},${crop.top},${crop.right},${crop.bottom}"
    }

    private fun loadBitmapIfNeeded(state: DualScreenReaderState) {
        val path = state.imagePath
        val key = cacheKeyFor(state)
        if (path.isNullOrEmpty() || key == null) {
            presentation?.setPageBitmap(null, null)
            return
        }
        val cached = bitmapCache.get(key)
        if (cached != null && !cached.isRecycled) {
            presentation?.setPageBitmap(key, cached)
            return
        }
        val crop = state.cropRect
        decodeExecutor.execute {
            val decoded = decodePageBitmap(path, crop)
            if (decoded != null) {
                bitmapCache.put(key, decoded)
            }
            mainHandler.post {
                val activeKey = cacheKeyFor(latestReaderState)
                if (activeKey == key) {
                    presentation?.setPageBitmap(key, decoded)
                }
            }
        }
    }

    private fun decodePageBitmap(path: String, cropRect: Rect?): Bitmap? {
        val file = File(path)
        if (!file.exists()) return null
        val maxDim = 1280
        var base: Bitmap? = null
        try {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(path, bounds)
            if (bounds.outWidth > 0 && bounds.outHeight > 0) {
                var sample = 1
                while (max(bounds.outWidth / sample, bounds.outHeight / sample) > maxDim) {
                    sample *= 2
                }
                val opts = BitmapFactory.Options().apply {
                    inSampleSize = sample
                    inPreferredConfig = Bitmap.Config.ARGB_8888
                }
                base = BitmapFactory.decodeFile(path, opts)
            }
            if (base == null) {
                base = decodeAvifFile(file, maxDim = maxDim, threads = 2)
            }
            if (base == null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                val source = ImageDecoder.createSource(file)
                base = ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
                    decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                    var sample = 1
                    while (max(info.size.width / sample, info.size.height / sample) > maxDim) {
                        sample *= 2
                    }
                    if (sample > 1) decoder.setTargetSampleSize(sample)
                }
            }
            val bitmap = base ?: return null
            if (cropRect == null || bounds.outWidth <= 0 || bounds.outHeight <= 0) {
                return bitmap
            }
            val scaleX = bitmap.width.toFloat() / bounds.outWidth.toFloat()
            val scaleY = bitmap.height.toFloat() / bounds.outHeight.toFloat()
            val cl = (cropRect.left * scaleX).toInt().coerceIn(0, bitmap.width - 1)
            val ct = (cropRect.top * scaleY).toInt().coerceIn(0, bitmap.height - 1)
            val cr = (cropRect.right * scaleX).toInt().coerceIn(cl + 1, bitmap.width)
            val cb = (cropRect.bottom * scaleY).toInt().coerceIn(ct + 1, bitmap.height)
            if (cl == 0 && ct == 0 && cr == bitmap.width && cb == bitmap.height) {
                return bitmap
            }
            return Bitmap.createBitmap(bitmap, cl, ct, cr - cl, cb - ct)
        } catch (_: Throwable) {
            return base
        }
    }

    override fun onDisplayAdded(displayId: Int) {
        if (wantActive) ensurePresentationShown()
        notifyAvailability()
    }

    override fun onDisplayRemoved(displayId: Int) {
        if (presentation?.display?.displayId == displayId) {
            dismissPresentation()
        }
        if (wantActive) ensurePresentationShown()
        notifyAvailability()
    }

    override fun onDisplayChanged(displayId: Int) {
        if (wantActive && presentation == null) {
            ensurePresentationShown()
        }
    }

    private fun notifyAvailability() {
        channel.invokeMethod(
            "onDisplayAvailabilityChanged",
            mapOf("available" to (findSecondaryDisplay() != null))
        )
    }

    fun onActivityResume() {
        activityInForeground = true
        if (wantActive) ensurePresentationShown()
    }

    fun onActivityPause() {
        activityInForeground = false
        dismissPresentation()
    }

    fun onActivityStop() {
        activityInForeground = false
        dismissPresentation()
    }

    fun onDestroy() {
        displayManager.unregisterDisplayListener(this)
        dismissPresentation()
        decodeExecutor.shutdown()
    }
}

class ReaderDualScreenPresentation(
    outerContext: Context,
    display: Display,
    onWebtoonGesture: (String, Float) -> Unit,
    onPanelTapped: (Int) -> Unit,
    onNavigate: (String) -> Unit,
    onToggleGuided: () -> Unit,
    onOpenChapter: (Int, Int) -> Unit,
    onOpenRandomManga: () -> Unit,
    onOpenManga: (Int) -> Unit,
    onTriggerLibraryUpdate: () -> Unit,
    onToggleDownloads: () -> Unit,
    onOpenDownloads: () -> Unit,
    onDetailsFilterChanged: (String) -> Unit,
    onDetailsToggleSort: () -> Unit,
    onDetailsChapterAction: (Int, String, List<Int>) -> Unit
) : Presentation(outerContext, display) {

    private lateinit var rootContainer: FrameLayout

    private val libraryView = BottomLibraryDashboardView(
        context = context,
        onOpenChapter = onOpenChapter,
        onOpenRandomManga = onOpenRandomManga,
        onOpenManga = onOpenManga,
        onTriggerLibraryUpdate = onTriggerLibraryUpdate,
        onToggleDownloads = onToggleDownloads,
        onOpenDownloads = onOpenDownloads
    )

    private val detailsView = BottomMangaDetailsChaptersView(
        context = context,
        onOpenChapter = onOpenChapter,
        onFilterChanged = onDetailsFilterChanged,
        onToggleSort = onDetailsToggleSort,
        onChapterAction = onDetailsChapterAction
    )

    private val overviewView = BottomPageOverviewView(
        context = context,
        onPanelTapped = onPanelTapped,
        onNavigate = onNavigate,
        onToggleGuided = onToggleGuided
    )

    private val webtoonView = BottomWebtoonSplitView(context, onWebtoonGesture)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // FLAG_NOT_FOCUSABLE prevents the secondary presentation from stealing
        // controller / D-pad / keyboard focus from the top screen on AYN Thor.
        window?.addFlags(
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
        )
        setCanceledOnTouchOutside(false)
        rootContainer = FrameLayout(context).apply {
            layoutParams = ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT
            )
            addView(
                libraryView,
                FrameLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.MATCH_PARENT
                )
            )
            addView(
                detailsView,
                FrameLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.MATCH_PARENT
                )
            )
            addView(
                overviewView,
                FrameLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.MATCH_PARENT
                )
            )
            addView(
                webtoonView,
                FrameLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.MATCH_PARENT
                )
            )
        }
        setContentView(rootContainer)
        setMode(DualScreenMode.LIBRARY)
    }

    fun setMode(mode: DualScreenMode) {
        libraryView.visibility = if (mode == DualScreenMode.LIBRARY) View.VISIBLE else View.GONE
        detailsView.visibility = if (mode == DualScreenMode.DETAILS) View.VISIBLE else View.GONE
        overviewView.visibility = if (mode == DualScreenMode.READER) View.VISIBLE else View.GONE
        webtoonView.visibility = if (mode == DualScreenMode.WEBTOON_SPLIT) View.VISIBLE else View.GONE
    }

    fun updateLibraryState(state: DualScreenLibraryState) {
        libraryView.updateState(state)
    }

    fun updateDetailsState(state: DualScreenDetailsState) {
        detailsView.updateState(state)
    }

    fun updateReaderState(state: DualScreenReaderState) {
        overviewView.updateState(state)
    }

    internal fun updateWebtoonState(state: WebtoonSplitState) {
        webtoonView.updateState(state)
    }

    fun setPageBitmap(key: String?, bitmap: Bitmap?) {
        overviewView.setPageBitmap(key, bitmap)
    }
}

private fun roundedBg(
    fillColor: Int,
    radiusPx: Float,
    strokeColor: Int = Color.TRANSPARENT,
    strokeWidthPx: Int = 0
): GradientDrawable = GradientDrawable().apply {
    shape = GradientDrawable.RECTANGLE
    cornerRadius = radiusPx
    setColor(fillColor)
    if (strokeWidthPx > 0) {
        setStroke(strokeWidthPx, strokeColor)
    }
}

private fun blendAlpha(color: Int, alpha: Int): Int =
    Color.argb(alpha.coerceIn(0, 255), Color.red(color), Color.green(color), Color.blue(color))

/**
 * Mode 1: 3DS/Steam-Deck style Companion Deck displayed on the AYN Thor bottom
 * 3.92" screen whenever browsing outside Manga Details or the Reader.
 *
 * - Top zone: Live Focused Series Spotlight (cover art, status, genres, synopsis, Resume/Details).
 * - Middle zone: Horizontally scrollable Cover-Art Shelf (Continue Reading | Fresh Updates toggle).
 * - Bottom zone: Auto-docking Active Download Bar (big primary bar = current chapter,
 *   thin hairline bar underneath = overall batch progress, Pause/Resume pill).
 */
class BottomLibraryDashboardView(
    context: Context,
    private val onOpenChapter: (Int, Int) -> Unit,
    private val onOpenRandomManga: () -> Unit,
    private val onOpenManga: (Int) -> Unit,
    private val onTriggerLibraryUpdate: () -> Unit,
    private val onToggleDownloads: () -> Unit,
    private val onOpenDownloads: () -> Unit
) : FrameLayout(context) {

    private val density = resources.displayMetrics.density
    private fun dp(v: Float): Int = (v * density + 0.5f).toInt()

    private val mainHandler = Handler(Looper.getMainLooper())
    private val coverExecutor = Executors.newFixedThreadPool(2)
    private val coverCache = object : LruCache<String, Bitmap>(36) {}

    private var activeShelf: String = "continue" // "continue" or "fresh"
    private var lastCatchUpSpotlightId: Int? = null
    private var lastState: DualScreenLibraryState? = null

    private var currentShelfCardH: Int = dp(156f)
    private var currentShelfCardW: Int = dp(106f)
    private var downloadAnimator: ValueAnimator? = null
    private var downloadBarVisible: Boolean = false
    private var downloadAnimFraction: Float = 0f

    private val rootColumn = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
        setPadding(dp(12f), dp(10f), dp(12f), dp(10f))
    }

    // Top 50%: Focused Series Spotlight (stays steady regardless of download bar state)
    private val heroContainer = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
    }

    // Bottom 50%: Continue Reading / Fresh Updates shelf (or Catch-up Chapters / Info) + download bar
    private val bottomHalfContainer = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
        clipChildren = true
        clipToPadding = true
    }

    private val shelfHeaderContainer = FrameLayout(context)
    private val shelfScroll = object : HorizontalScrollView(context) {
        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            val availH = MeasureSpec.getSize(heightMeasureSpec)
            val availW = MeasureSpec.getSize(widthMeasureSpec)
            if (availH > 0) {
                syncShelfCardSizes(availH, availW)
            }
            super.onMeasure(widthMeasureSpec, heightMeasureSpec)
        }
    }.apply {
        isHorizontalScrollBarEnabled = false
        overScrollMode = View.OVER_SCROLL_NEVER
    }
    private val shelfRow = LinearLayout(context).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
    }

    private val catchUpDetailScroll = ScrollView(context).apply {
        isVerticalScrollBarEnabled = true
        overScrollMode = View.OVER_SCROLL_NEVER
        visibility = View.GONE
    }
    private val catchUpDetailColumn = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
        setPadding(0, 0, 0, dp(4f))
    }

    private val downloadContainer = FrameLayout(context).apply {
        visibility = View.GONE
        clipChildren = true
        clipToPadding = true
    }

    init {
        shelfScroll.addView(
            shelfRow,
            LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.MATCH_PARENT)
        )
        catchUpDetailScroll.addView(
            catchUpDetailColumn,
            LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
        )

        bottomHalfContainer.addView(
            shelfHeaderContainer,
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply {
                bottomMargin = dp(6f)
            }
        )
        bottomHalfContainer.addView(
            shelfScroll,
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                0,
                1f
            )
        )
        bottomHalfContainer.addView(
            catchUpDetailScroll,
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                0,
                1f
            )
        )
        bottomHalfContainer.addView(
            downloadContainer,
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                0
            )
        )

        // Exact 50/50 split between Spotlight Hero and Bottom Deck
        rootColumn.addView(
            heroContainer,
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                0,
                1f
            )
        )
        rootColumn.addView(
            bottomHalfContainer,
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                0,
                1f
            ).apply {
                topMargin = dp(8f)
            }
        )
        addView(
            rootColumn,
            LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
        )
    }

    override fun onDetachedFromWindow() {
        super.onDetachedFromWindow()
        downloadAnimator?.cancel()
        downloadAnimator = null
        coverExecutor.shutdownNow()
    }

    private fun syncShelfCardSizes(availH: Int, availW: Int) {
        val cardH = availH.coerceAtLeast(dp(64f))
        val cardW = (cardH * 0.68f).toInt().coerceAtLeast(dp(48f))
        currentShelfCardH = cardH
        currentShelfCardW = cardW
        for (i in 0 until shelfRow.childCount) {
            val child = shelfRow.getChildAt(i)
            val lp = child.layoutParams as? LinearLayout.LayoutParams ?: continue
            if (child.tag == TAG_EMPTY_SHELF) {
                val emptyW = if (availW > 0) availW else dp(280f)
                lp.width = emptyW
                lp.height = cardH
            } else {
                lp.width = cardW
                lp.height = cardH
            }
        }
    }

    fun updateState(state: DualScreenLibraryState) {
        val prev = lastState
        if (state == prev) return
        lastState = state

        val themeChanged = prev == null ||
            prev.backgroundColor != state.backgroundColor ||
            prev.surfaceColor != state.surfaceColor ||
            prev.textColor != state.textColor ||
            prev.accentColor != state.accentColor

        if (themeChanged) {
            setBackgroundColor(state.backgroundColor)
        }

        val heroChanged = themeChanged ||
            prev.spotlight != state.spotlight ||
            prev.totalManga != state.totalManga ||
            prev.readTodayCount != state.readTodayCount ||
            prev.isUpdating != state.isUpdating ||
            prev.updateProgressLabel != state.updateProgressLabel ||
            (prev.catchUpContext == null) != (state.catchUpContext == null) ||
            prev.catchUpContext?.summaryLabel != state.catchUpContext?.summaryLabel ||
            prev.catchUpContext?.statusLabel != state.catchUpContext?.statusLabel ||
            prev.catchUpContext?.lastReadLabel != state.catchUpContext?.lastReadLabel ||
            prev.catchUpContext?.latestDropLabel != state.catchUpContext?.latestDropLabel
        if (heroChanged) {
            renderHeroSection(state)
        }

        val shelfChanged = themeChanged ||
            prev.recentItems != state.recentItems ||
            prev.freshUpdates != state.freshUpdates ||
            prev.catchUpContext != state.catchUpContext ||
            (state.catchUpContext != null && prev.spotlight?.mangaId != state.spotlight?.mangaId)
        if (shelfChanged) {
            renderShelfSection(state)
        }

        val downloadChanged = themeChanged || prev.downloadSummary != state.downloadSummary
        if (downloadChanged) {
            renderDownloadBar(state)
        }
    }

    private fun renderHeroSection(state: DualScreenLibraryState) {
        heroContainer.removeAllViews()
        val mutedText = blendAlpha(state.textColor, 175)
        val catchUp = state.catchUpContext

        // Keep an exact 50/50 split between the Spotlight Hero and the Bottom Deck.
        val heroLp = heroContainer.layoutParams as? LinearLayout.LayoutParams
        if (heroLp != null && (heroLp.height != 0 || heroLp.weight != 1f)) {
            heroLp.height = 0
            heroLp.weight = 1f
            heroContainer.layoutParams = heroLp
        }

        // Compact Top Bar: Eyebrow + Read Today (or Catch-up count) + [Update] [Random]
        val topBar = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply {
                bottomMargin = dp(7f)
            }
        }

        val eyebrowText = if (catchUp != null) {
            buildString {
                append(
                    if (state.spotlight?.isHighlighted == true) "CATCH-UP SPOTLIGHT" else "CATCH-UP"
                )
                if (catchUp.summaryLabel.isNotEmpty()) {
                    append("  •  ${catchUp.summaryLabel}")
                }
            }
        } else {
            buildString {
                append(
                    if (state.spotlight?.isHighlighted == true) "NOW HIGHLIGHTED" else "UP NEXT"
                )
                if (state.readTodayCount > 0) {
                    append("  •  ${state.readTodayCount} ch today")
                }
            }
        }
        topBar.addView(
            TextView(context).apply {
                text = eyebrowText
                setTextColor(state.accentColor)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 10.5f)
                typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
                letterSpacing = 0.06f
                maxLines = 1
                ellipsize = TextUtils.TruncateAt.END
            },
            LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
                rightMargin = dp(6f)
            }
        )

        val showRandom = catchUp == null && state.totalManga > 0
        val updateBtnText = when {
            state.isUpdating && state.updateProgressLabel.isNotEmpty() ->
                "Stop ${state.updateProgressLabel}"
            state.isUpdating -> "Updating…"
            else -> "Update"
        }
        val updateBtn = TextView(context).apply {
            text = updateBtnText
            setTextColor(if (state.isUpdating) Color.WHITE else state.accentColor)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 10.5f)
            typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
            setPadding(dp(9f), dp(4f), dp(9f), dp(4f))
            background = if (state.isUpdating) {
                roundedBg(state.accentColor, dp(12f).toFloat())
            } else {
                roundedBg(
                    fillColor = state.surfaceColor,
                    radiusPx = dp(12f).toFloat(),
                    strokeColor = blendAlpha(state.accentColor, 90),
                    strokeWidthPx = max(1, dp(1f))
                )
            }
            setOnClickListener { onTriggerLibraryUpdate() }
        }
        topBar.addView(
            updateBtn,
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply {
                if (showRandom) rightMargin = dp(5f)
            }
        )

        if (showRandom) {
            val randomBtn = TextView(context).apply {
                text = "Random"
                setTextColor(Color.WHITE)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 10.5f)
                typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
                setPadding(dp(9f), dp(4f), dp(9f), dp(4f))
                background = roundedBg(state.accentColor, dp(12f).toFloat())
                setOnClickListener { onOpenRandomManga() }
            }
            topBar.addView(randomBtn)
        }
        heroContainer.addView(topBar)

        val spotlight = state.spotlight
        if (spotlight == null) {
            heroContainer.addView(
                TextView(context).apply {
                    text = if (catchUp != null) {
                        "All caught up for your selected categories."
                    } else {
                        "Browse your library on the top screen to preview any series here."
                    }
                    setTextColor(mutedText)
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
                    gravity = Gravity.CENTER_VERTICAL
                    setPadding(dp(14f), dp(14f), dp(14f), dp(14f))
                    background = roundedBg(state.surfaceColor, dp(12f).toFloat())
                },
                LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    0,
                    1f
                )
            )
            return
        }

        // Spotlight Hero Card (50/50 stretched hero with dynamic cover scaling)
        var heroCoverRef: FrameLayout? = null
        val heroCard = object : LinearLayout(context) {
            override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
                val availW = MeasureSpec.getSize(widthMeasureSpec) - paddingLeft - paddingRight
                val availH = MeasureSpec.getSize(heightMeasureSpec) - paddingTop - paddingBottom
                val cover = heroCoverRef
                if (cover != null && availH > 0) {
                    val targetH = availH.coerceIn(dp(96f), dp(260f))
                    val maxW = if (availW > 0) (availW * 0.36f).toInt() else (targetH * 0.68f).toInt()
                    val targetW = (targetH * 0.68f).toInt().coerceIn(dp(64f), max(dp(64f), maxW))
                    val lp = cover.layoutParams as? LayoutParams
                    if (lp != null) {
                        lp.width = targetW
                        lp.height = targetH
                    }
                }
                super.onMeasure(widthMeasureSpec, heightMeasureSpec)
            }
        }.apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(10f), dp(10f), dp(10f), dp(10f))
            background = roundedBg(
                fillColor = state.surfaceColor,
                radiusPx = dp(12f).toFloat(),
                strokeColor = blendAlpha(state.accentColor, 55),
                strokeWidthPx = max(1, dp(1f))
            )
        }

        val initialCoverH = dp(148f)
        val initialCoverW = (initialCoverH * 0.68f).toInt()
        val coverFrame = buildRoundedCoverFrame(
            coverPath = spotlight.coverPath,
            fallbackTitle = spotlight.title,
            radiusPx = dp(8f).toFloat(),
            state = state
        ).apply {
            setOnClickListener { onOpenManga(spotlight.mangaId) }
        }
        heroCoverRef = coverFrame
        heroCard.addView(
            coverFrame,
            LinearLayout.LayoutParams(initialCoverW, initialCoverH).apply {
                rightMargin = dp(11f)
            }
        )

        val infoCol = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
        }
        infoCol.addView(
            TextView(context).apply {
                text = spotlight.title
                setTextColor(state.textColor)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 14.5f)
                typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
                maxLines = 2
                ellipsize = TextUtils.TruncateAt.END
            }
        )
        if (spotlight.subtitle.isNotEmpty()) {
            infoCol.addView(
                TextView(context).apply {
                    text = spotlight.subtitle
                    setTextColor(state.accentColor)
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
                    typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                },
                LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT
                ).apply {
                    topMargin = dp(2f)
                }
            )
        }

        if (spotlight.genres.isNotEmpty()) {
            val genreRow = LinearLayout(context).apply {
                orientation = LinearLayout.HORIZONTAL
            }
            for ((idx, g) in spotlight.genres.take(3).withIndex()) {
                genreRow.addView(
                    TextView(context).apply {
                        text = g
                        setTextColor(blendAlpha(state.textColor, 215))
                        setTextSize(TypedValue.COMPLEX_UNIT_SP, 9.5f)
                        maxLines = 1
                        ellipsize = TextUtils.TruncateAt.END
                        setPadding(dp(6f), dp(2f), dp(6f), dp(2f))
                        background = roundedBg(
                            fillColor = blendAlpha(state.textColor, 22),
                            radiusPx = dp(8f).toFloat()
                        )
                    },
                    LinearLayout.LayoutParams(
                        ViewGroup.LayoutParams.WRAP_CONTENT,
                        ViewGroup.LayoutParams.WRAP_CONTENT
                    ).apply {
                        if (idx > 0) leftMargin = dp(4f)
                    }
                )
            }
            infoCol.addView(
                genreRow,
                LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT
                ).apply {
                    topMargin = dp(5f)
                }
            )
        }

        if (spotlight.description.isNotEmpty()) {
            infoCol.addView(
                TextView(context).apply {
                    text = spotlight.description
                    setTextColor(mutedText)
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 10.5f)
                    maxLines = 4
                    ellipsize = TextUtils.TruncateAt.END
                },
                LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    0,
                    1f
                ).apply {
                    topMargin = dp(5f)
                }
            )
        } else {
            infoCol.addView(
                View(context),
                LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f)
            )
        }

        // Action Buttons Row: [ Resume / Start ]  [ Details ]
        val actionsRow = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        val showSelectBadge = state.showGamepadPrompts && spotlight.isHighlighted
        val primaryBtn = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(12f), dp(5f), dp(if (showSelectBadge) 8f else 12f), dp(5f))
            background = roundedBg(state.accentColor, dp(12f).toFloat())
            setOnClickListener {
                val chId = spotlight.resumeChapterId
                if (chId != null) {
                    onOpenChapter(spotlight.mangaId, chId)
                } else {
                    onOpenManga(spotlight.mangaId)
                }
            }
        }
        primaryBtn.addView(
            TextView(context).apply {
                text = spotlight.resumeLabel
                setTextColor(Color.WHITE)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
                typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
            }
        )
        if (showSelectBadge) {
            primaryBtn.addView(
                TextView(context).apply {
                    text = "SELECT"
                    setTextColor(Color.WHITE)
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 8f)
                    typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
                    gravity = Gravity.CENTER
                    setPadding(dp(4.5f), dp(1.5f), dp(4.5f), dp(1.5f))
                    layoutParams = LinearLayout.LayoutParams(
                        ViewGroup.LayoutParams.WRAP_CONTENT,
                        ViewGroup.LayoutParams.WRAP_CONTENT
                    ).apply {
                        marginStart = dp(6f)
                    }
                    background = roundedBg(
                        fillColor = Color.argb(72, 0, 0, 0),
                        radiusPx = dp(4f).toFloat(),
                        strokeColor = Color.argb(150, 255, 255, 255),
                        strokeWidthPx = max(1, dp(1f))
                    )
                }
            )
        }
        actionsRow.addView(
            primaryBtn,
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply {
                rightMargin = dp(6f)
            }
        )

        val detailsBtn = TextView(context).apply {
            text = "Details"
            setTextColor(state.textColor)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
            typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
            gravity = Gravity.CENTER
            setPadding(dp(11f), dp(5f), dp(11f), dp(5f))
            background = roundedBg(
                fillColor = blendAlpha(state.textColor, 20),
                radiusPx = dp(12f).toFloat(),
                strokeColor = blendAlpha(state.textColor, 40),
                strokeWidthPx = max(1, dp(1f))
            )
            setOnClickListener { onOpenManga(spotlight.mangaId) }
        }
        actionsRow.addView(detailsBtn)

        infoCol.addView(
            actionsRow,
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply {
                topMargin = dp(6f)
            }
        )

        heroCard.addView(
            infoCol,
            LinearLayout.LayoutParams(
                0,
                ViewGroup.LayoutParams.MATCH_PARENT,
                1f
            )
        )
        heroContainer.addView(
            heroCard,
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f)
        )
    }

    private fun renderShelfSection(state: DualScreenLibraryState) {
        val catchUp = state.catchUpContext
        if (catchUp != null) {
            renderCatchUpBottomSection(state, catchUp)
            return
        }

        lastCatchUpSpotlightId = null
        catchUpDetailScroll.visibility = View.GONE
        shelfScroll.visibility = View.VISIBLE

        val prevScrollX = shelfScroll.scrollX
        val mutedText = blendAlpha(state.textColor, 175)

        // Shelf Header: Title + [ Continue | Fresh ] segmented toggle
        shelfHeaderContainer.removeAllViews()
        val headerRow = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        headerRow.addView(
            TextView(context).apply {
                text = if (activeShelf == "continue") "CONTINUE READING" else "FRESH UPDATES"
                setTextColor(mutedText)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 10.5f)
                typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
                letterSpacing = 0.06f
            },
            LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
        )

        val toggleGroup = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            setPadding(dp(2f), dp(2f), dp(2f), dp(2f))
            background = roundedBg(
                fillColor = state.surfaceColor,
                radiusPx = dp(12f).toFloat(),
                strokeColor = blendAlpha(state.textColor, 26),
                strokeWidthPx = max(1, dp(1f))
            )
        }
        fun buildTab(key: String, label: String): View {
            val selected = activeShelf == key
            return TextView(context).apply {
                text = label
                setTextColor(if (selected) Color.WHITE else mutedText)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 10f)
                typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
                setPadding(dp(9f), dp(3f), dp(9f), dp(3f))
                background = if (selected) roundedBg(state.accentColor, dp(10f).toFloat()) else null
                setOnClickListener {
                    if (activeShelf != key) {
                        activeShelf = key
                        shelfScroll.scrollTo(0, 0)
                        renderShelfSection(state)
                    }
                }
            }
        }
        toggleGroup.addView(buildTab("continue", "Continue"))
        toggleGroup.addView(buildTab("fresh", "Fresh"))
        headerRow.addView(toggleGroup)
        shelfHeaderContainer.addView(
            headerRow,
            LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
        )

        // Horizontal Cover Strip (card dimensions dynamically track shelfScroll height)
        shelfRow.removeAllViews()
        val cardW = currentShelfCardW
        val cardH = currentShelfCardH
        val gap = dp(8f)

        if (activeShelf == "continue") {
            if (state.recentItems.isEmpty()) {
                shelfRow.addView(
                    buildEmptyShelfCard(
                        text = "Start reading any series to populate Continue Reading.",
                        heightPx = cardH,
                        state = state,
                        mutedText = mutedText
                    )
                )
            } else {
                for ((idx, item) in state.recentItems.withIndex()) {
                    val caption = if (item.progressLabel.isNotEmpty() && !item.progressLabel.endsWith("unread")) {
                        "${item.chapterName} • ${item.progressLabel}"
                    } else {
                        item.chapterName
                    }
                    shelfRow.addView(
                        buildCoverShelfCard(
                            title = item.mangaTitle,
                            caption = caption,
                            unreadCount = item.unreadCount,
                            progressFraction = item.progressFraction,
                            coverPath = item.coverPath,
                            state = state,
                            onClick = { onOpenChapter(item.mangaId, item.chapterId) }
                        ),
                        LinearLayout.LayoutParams(cardW, cardH).apply {
                            if (idx > 0) leftMargin = gap
                        }
                    )
                }
            }
        } else {
            if (state.freshUpdates.isEmpty()) {
                shelfRow.addView(
                    buildEmptyShelfCard(
                        text = "All caught up — no unread updates right now.",
                        heightPx = cardH,
                        state = state,
                        mutedText = mutedText
                    )
                )
            } else {
                for ((idx, item) in state.freshUpdates.withIndex()) {
                    shelfRow.addView(
                        buildCoverShelfCard(
                            title = item.mangaTitle,
                            caption = item.updatedLabel,
                            unreadCount = item.unreadCount,
                            progressFraction = 0f,
                            coverPath = item.coverPath,
                            state = state,
                            onClick = {
                                val chId = item.chapterId
                                if (chId != null) {
                                    onOpenChapter(item.mangaId, chId)
                                } else {
                                    onOpenManga(item.mangaId)
                                }
                            }
                        ),
                        LinearLayout.LayoutParams(cardW, cardH).apply {
                            if (idx > 0) leftMargin = gap
                        }
                    )
                }
            }
        }

        shelfScroll.post { shelfScroll.scrollTo(prevScrollX, 0) }
    }

    private fun renderCatchUpBottomSection(
        state: DualScreenLibraryState,
        catchUp: DualScreenCatchUpContext
    ) {
        val mutedText = blendAlpha(state.textColor, 175)
        shelfScroll.visibility = View.GONE
        catchUpDetailScroll.visibility = View.VISIBLE

        val spotlightId = state.spotlight?.mangaId
        val targetChanged = lastCatchUpSpotlightId != spotlightId
        lastCatchUpSpotlightId = spotlightId
        val prevScrollY = if (targetChanged) 0 else catchUpDetailScroll.scrollY

        shelfHeaderContainer.removeAllViews()
        val headerTitle = if (catchUp.chapters.isNotEmpty()) {
            "UP-NEXT CHAPTERS (${catchUp.chapters.size})"
        } else {
            "UP-NEXT CHAPTERS"
        }
        shelfHeaderContainer.addView(
            TextView(context).apply {
                text = headerTitle
                setTextColor(mutedText)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 10.5f)
                typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
                letterSpacing = 0.06f
                maxLines = 1
                ellipsize = TextUtils.TruncateAt.END
            },
            LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
        )

        catchUpDetailColumn.removeAllViews()
        val spotlight = state.spotlight
        if (spotlight == null) {
            catchUpDetailColumn.addView(
                TextView(context).apply {
                    text = "Highlight a Catch-up series on the top screen to inspect its unread chapters."
                    setTextColor(mutedText)
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 11.5f)
                    setPadding(dp(12f), dp(12f), dp(12f), dp(12f))
                    background = roundedBg(state.surfaceColor, dp(10f).toFloat())
                }
            )
            catchUpDetailScroll.post { catchUpDetailScroll.scrollTo(0, 0) }
            return
        }

        // Non-duplicated Catch-up pills above the chapter list (timing, categories, creator)
        val metaWrap = buildTagWrapContainer(hGap = dp(5f), vGap = dp(5f))
        if (catchUp.statusLabel.isNotEmpty()) {
            metaWrap.addView(
                buildTagBubble(
                    label = catchUp.statusLabel,
                    textColor = Color.WHITE,
                    fillColor = state.accentColor,
                    strokeColor = state.accentColor,
                    bold = true,
                    textSizeSp = 10f,
                    hPadDp = 8.5f,
                    vPadDp = 3f
                )
            )
        }
        for (timing in listOf(catchUp.lastReadLabel, catchUp.latestDropLabel)) {
            if (timing.isNotEmpty()) {
                metaWrap.addView(
                    buildTagBubble(
                        label = timing,
                        textColor = blendAlpha(state.textColor, 225),
                        fillColor = blendAlpha(state.textColor, 20),
                        strokeColor = blendAlpha(state.textColor, 38),
                        bold = false,
                        textSizeSp = 10f,
                        hPadDp = 8.5f,
                        vPadDp = 3f
                    )
                )
            }
        }
        for (cat in catchUp.categoryNames) {
            val clean = cat.trim()
            if (clean.isNotEmpty()) {
                metaWrap.addView(
                    buildTagBubble(
                        label = clean,
                        textColor = state.textColor,
                        fillColor = blendAlpha(state.accentColor, 28),
                        strokeColor = blendAlpha(state.accentColor, 90),
                        bold = true,
                        textSizeSp = 10f,
                        hPadDp = 8.5f,
                        vPadDp = 3f
                    )
                )
            }
        }
        if (catchUp.authorLabel.isNotEmpty()) {
            for (creator in catchUp.authorLabel.split("•")) {
                val clean = creator.trim()
                if (clean.isNotEmpty()) {
                    metaWrap.addView(
                        buildTagBubble(
                            label = clean,
                            textColor = blendAlpha(state.textColor, 220),
                            fillColor = blendAlpha(state.textColor, 18),
                            strokeColor = blendAlpha(state.textColor, 34),
                            bold = false,
                            textSizeSp = 10f,
                            hPadDp = 8.5f,
                            vPadDp = 3f
                        )
                    )
                }
            }
        }
        if (metaWrap.childCount > 0) {
            catchUpDetailColumn.addView(
                metaWrap,
                LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT
                ).apply {
                    bottomMargin = dp(8f)
                }
            )
        }

        if (catchUp.chapters.isEmpty()) {
            catchUpDetailColumn.addView(
                TextView(context).apply {
                    text = if (catchUp.chaptersLoading) {
                        "Loading unread chapters…"
                    } else {
                        "No unread chapters available."
                    }
                    setTextColor(mutedText)
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 11.5f)
                    setPadding(dp(12f), dp(12f), dp(12f), dp(12f))
                    background = roundedBg(state.surfaceColor, dp(10f).toFloat())
                }
            )
        } else {
            for ((idx, ch) in catchUp.chapters.withIndex()) {
                val isNew = catchUp.newChapterIds.contains(ch.id)
                val card = LinearLayout(context).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                    setPadding(dp(11f), dp(8f), dp(10f), dp(8f))
                    background = roundedBg(
                        fillColor = if (ch.isCurrent) {
                            blendAlpha(state.accentColor, 34)
                        } else {
                            state.surfaceColor
                        },
                        radiusPx = dp(10f).toFloat(),
                        strokeColor = if (ch.isCurrent) {
                            blendAlpha(state.accentColor, 130)
                        } else {
                            blendAlpha(state.textColor, 20)
                        },
                        strokeWidthPx = max(1, dp(1f))
                    )
                    setOnClickListener {
                        onOpenChapter(spotlight.mangaId, ch.id)
                    }
                }

                val textCol = LinearLayout(context).apply {
                    orientation = LinearLayout.VERTICAL
                }

                val titleRow = LinearLayout(context).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                }
                titleRow.addView(
                    TextView(context).apply {
                        text = ch.name
                        setTextColor(state.textColor)
                        setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
                        typeface = Typeface.create(
                            Typeface.DEFAULT,
                            if (ch.isCurrent || isNew) Typeface.BOLD else Typeface.NORMAL
                        )
                        maxLines = 1
                        ellipsize = TextUtils.TruncateAt.END
                    },
                    LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
                        rightMargin = dp(6f)
                    }
                )
                if (isNew) {
                    titleRow.addView(
                        TextView(context).apply {
                            text = "NEW"
                            setTextColor(Color.WHITE)
                            setTextSize(TypedValue.COMPLEX_UNIT_SP, 8.5f)
                            typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
                            setPadding(dp(5f), dp(1.5f), dp(5f), dp(1.5f))
                            background = roundedBg(state.accentColor, dp(6f).toFloat())
                        }
                    )
                }
                textCol.addView(titleRow)

                val metaParts = mutableListOf<String>()
                if (ch.isCurrent) metaParts.add("Up next")
                val releaseDate = ch.releaseDate?.trim().orEmpty()
                if (releaseDate.isNotEmpty()) metaParts.add(releaseDate)
                if (ch.lastPageRead > 0 && ch.pageCount > 0) {
                    metaParts.add("p.${ch.lastPageRead + 1}/${ch.pageCount}")
                } else if (ch.lastPageRead > 0) {
                    metaParts.add("p.${ch.lastPageRead + 1}")
                }
                val scan = ch.scanlator?.trim().orEmpty()
                if (scan.isNotEmpty()) metaParts.add(scan)
                if (ch.isDownloaded) metaParts.add("DL")
                if (ch.isBookmarked) metaParts.add("★")

                if (metaParts.isNotEmpty()) {
                    textCol.addView(
                        TextView(context).apply {
                            text = metaParts.joinToString("  •  ")
                            setTextColor(if (ch.isCurrent) state.accentColor else mutedText)
                            setTextSize(TypedValue.COMPLEX_UNIT_SP, 10f)
                            maxLines = 1
                            ellipsize = TextUtils.TruncateAt.END
                        },
                        LinearLayout.LayoutParams(
                            ViewGroup.LayoutParams.MATCH_PARENT,
                            ViewGroup.LayoutParams.WRAP_CONTENT
                        ).apply {
                            topMargin = dp(2f)
                        }
                    )
                }

                card.addView(
                    textCol,
                    LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
                        rightMargin = dp(8f)
                    }
                )

                card.addView(
                    TextView(context).apply {
                        text = "▶"
                        setTextColor(if (ch.isCurrent) Color.WHITE else state.accentColor)
                        setTextSize(TypedValue.COMPLEX_UNIT_SP, 10f)
                        gravity = Gravity.CENTER
                        setPadding(dp(7f), dp(4f), dp(6f), dp(4f))
                        background = roundedBg(
                            fillColor = if (ch.isCurrent) {
                                state.accentColor
                            } else {
                                blendAlpha(state.accentColor, 30)
                            },
                            radiusPx = dp(8f).toFloat()
                        )
                    }
                )

                catchUpDetailColumn.addView(
                    card,
                    LinearLayout.LayoutParams(
                        ViewGroup.LayoutParams.MATCH_PARENT,
                        ViewGroup.LayoutParams.WRAP_CONTENT
                    ).apply {
                        if (idx > 0) topMargin = dp(6f)
                    }
                )
            }
        }

        catchUpDetailScroll.post { catchUpDetailScroll.scrollTo(0, prevScrollY) }
    }

    private fun buildEmptyShelfCard(
        text: String,
        heightPx: Int,
        state: DualScreenLibraryState,
        mutedText: Int
    ): View = TextView(context).apply {
        tag = TAG_EMPTY_SHELF
        this.text = text
        setTextColor(mutedText)
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 11.5f)
        gravity = Gravity.CENTER_VERTICAL
        setPadding(dp(12f), dp(10f), dp(12f), dp(10f))
        background = roundedBg(state.surfaceColor, dp(10f).toFloat())
        val emptyW = if (shelfScroll.width > 0) shelfScroll.width else dp(280f)
        layoutParams = LinearLayout.LayoutParams(emptyW, heightPx)
    }

    private fun buildCoverShelfCard(
        title: String,
        caption: String,
        unreadCount: Int,
        progressFraction: Float,
        coverPath: String?,
        state: DualScreenLibraryState,
        onClick: () -> Unit
    ): View {
        val radius = dp(9f).toFloat()
        val card = buildRoundedCoverFrame(
            coverPath = coverPath,
            fallbackTitle = title,
            radiusPx = radius,
            state = state
        )
        card.setOnClickListener { onClick() }

        // Full-height dark gradient scrim (transparent top ~40%, dark bottom ~60%) — scales cleanly at any height
        val scrim = View(context).apply {
            background = GradientDrawable(
                GradientDrawable.Orientation.TOP_BOTTOM,
                intArrayOf(Color.TRANSPARENT, Color.TRANSPARENT, 0x70000000, 0xE6000000.toInt())
            )
        }
        card.addView(
            scrim,
            LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
        )

        // Top-right unread badge pill
        if (unreadCount > 0) {
            val badge = TextView(context).apply {
                text = if (unreadCount > 99) "99+" else "$unreadCount"
                setTextColor(Color.WHITE)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 9.5f)
                typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
                setPadding(dp(5f), dp(1.5f), dp(5f), dp(1.5f))
                background = roundedBg(state.accentColor, dp(7f).toFloat())
            }
            card.addView(
                badge,
                LayoutParams(
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                    Gravity.TOP or Gravity.END
                ).apply {
                    topMargin = dp(4f)
                    rightMargin = dp(4f)
                }
            )
        }

        // Bottom text overlay
        val textCol = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(6f), 0, dp(6f), dp(if (progressFraction > 0.01f) 7f else 5f))
        }
        textCol.addView(
            TextView(context).apply {
                text = title
                setTextColor(Color.WHITE)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 10.5f)
                typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
                maxLines = 1
                ellipsize = TextUtils.TruncateAt.END
            }
        )
        if (caption.isNotEmpty()) {
            textCol.addView(
                TextView(context).apply {
                    text = caption
                    setTextColor(0xD8FFFFFF.toInt())
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 9f)
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                }
            )
        }
        card.addView(
            textCol,
            LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.BOTTOM)
        )

        // Thin reading progress bar along bottom edge (weight-based so it scales smoothly with card width)
        if (progressFraction > 0.01f) {
            val barH = dp(3f)
            card.addView(
                buildProgressBarTrack(
                    fraction = progressFraction,
                    heightPx = barH,
                    fillColor = state.accentColor,
                    trackColor = 0x55FFFFFF
                ),
                LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, barH, Gravity.BOTTOM)
            )
        }

        return card
    }

    private fun renderDownloadBar(state: DualScreenLibraryState) {
        val summary = state.downloadSummary
        val lp = downloadContainer.layoutParams as LinearLayout.LayoutParams
        val targetMargin = dp(8f)

        if (summary == null) {
            if (!downloadBarVisible) {
                downloadContainer.visibility = View.GONE
                downloadContainer.removeAllViews()
                lp.height = 0
                lp.topMargin = 0
                return
            }
            downloadBarVisible = false

            val currentHeight = downloadContainer.height
            if (!isLaidOut || currentHeight <= 0) {
                downloadAnimator?.cancel()
                downloadAnimFraction = 0f
                downloadContainer.visibility = View.GONE
                downloadContainer.removeAllViews()
                downloadContainer.alpha = 1f
                lp.height = 0
                lp.topMargin = 0
                downloadContainer.requestLayout()
                return
            }

            // Slide download bar smoothly down and let Continue Reading / Fresh grow back to 50%
            val fullHeight = if (downloadAnimFraction > 0.05f) {
                (currentHeight / downloadAnimFraction).toInt()
            } else {
                currentHeight
            }.coerceAtLeast(dp(64f))
            val startFrac = downloadAnimFraction.coerceIn(0.01f, 1f)

            downloadAnimator?.cancel()
            downloadAnimator = ValueAnimator.ofFloat(startFrac, 0f).apply {
                duration = (240L * startFrac).toLong().coerceAtLeast(80L)
                interpolator = PathInterpolator(0.4f, 0f, 0.2f, 1f)
                addUpdateListener { anim ->
                    val f = anim.animatedValue as Float
                    downloadAnimFraction = f
                    lp.height = (fullHeight * f).toInt()
                    lp.topMargin = (targetMargin * f).toInt()
                    downloadContainer.getChildAt(0)?.translationY = fullHeight * (1f - f)
                    downloadContainer.alpha = f
                    downloadContainer.requestLayout()
                }
                addListener(object : AnimatorListenerAdapter() {
                    private var cancelled = false
                    override fun onAnimationCancel(animation: Animator) {
                        cancelled = true
                    }
                    override fun onAnimationEnd(animation: Animator) {
                        if (cancelled || downloadBarVisible) return
                        downloadAnimFraction = 0f
                        downloadContainer.visibility = View.GONE
                        downloadContainer.removeAllViews()
                        downloadContainer.alpha = 1f
                        lp.height = 0
                        lp.topMargin = 0
                        downloadContainer.requestLayout()
                    }
                })
                start()
            }
            return
        }

        val card = buildDownloadBarCard(state, summary)
        val existingTranslationY = downloadContainer.getChildAt(0)?.translationY ?: 0f
        downloadContainer.removeAllViews()
        downloadContainer.addView(
            card,
            LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
        )

        if (downloadBarVisible) {
            // Already visible (or currently sliding in): just refresh content in place
            if (downloadAnimator?.isRunning == true) {
                card.translationY = existingTranslationY
            }
            return
        }

        downloadBarVisible = true
        val containerWidth = bottomHalfContainer.width
        if (!isLaidOut || containerWidth <= 0) {
            // Initial render before first layout: show immediately at full height
            downloadAnimator?.cancel()
            downloadAnimFraction = 1f
            downloadContainer.visibility = View.VISIBLE
            downloadContainer.alpha = 1f
            lp.height = ViewGroup.LayoutParams.WRAP_CONTENT
            lp.topMargin = targetMargin
            downloadContainer.requestLayout()
            return
        }

        // Measure natural height of the download bar and slide it up from the bottom
        val widthSpec = MeasureSpec.makeMeasureSpec(containerWidth, MeasureSpec.EXACTLY)
        val heightSpec = MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED)
        card.measure(widthSpec, heightSpec)
        val targetH = card.measuredHeight.coerceAtLeast(dp(64f))
        val startFrac = downloadAnimFraction.coerceIn(0f, 0.99f)

        downloadAnimator?.cancel()
        downloadContainer.visibility = View.VISIBLE
        downloadAnimator = ValueAnimator.ofFloat(startFrac, 1f).apply {
            duration = (260L * (1f - startFrac)).toLong().coerceAtLeast(80L)
            interpolator = PathInterpolator(0.2f, 0f, 0f, 1f)
            addUpdateListener { anim ->
                val f = anim.animatedValue as Float
                downloadAnimFraction = f
                lp.height = (targetH * f).toInt()
                lp.topMargin = (targetMargin * f).toInt()
                downloadContainer.getChildAt(0)?.translationY = targetH * (1f - f)
                downloadContainer.alpha = (f * 1.35f).coerceIn(0f, 1f)
                downloadContainer.requestLayout()
            }
            addListener(object : AnimatorListenerAdapter() {
                private var cancelled = false
                override fun onAnimationCancel(animation: Animator) {
                    cancelled = true
                }
                override fun onAnimationEnd(animation: Animator) {
                    if (cancelled || !downloadBarVisible) return
                    downloadAnimFraction = 1f
                    lp.height = ViewGroup.LayoutParams.WRAP_CONTENT
                    lp.topMargin = targetMargin
                    downloadContainer.getChildAt(0)?.translationY = 0f
                    downloadContainer.alpha = 1f
                    downloadContainer.requestLayout()
                }
            })
            start()
        }
    }

    private fun buildDownloadBarCard(
        state: DualScreenLibraryState,
        summary: DownloadQueueSummary
    ): View {
        val mutedText = blendAlpha(state.textColor, 175)
        val overallPct = (summary.overallProgress * 100f).toInt().coerceIn(0, 100)
        val chapterPct = (summary.chapterProgress * 100f).toInt().coerceIn(0, 100)

        val card = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(11f), dp(8f), dp(11f), dp(8f))
            background = roundedBg(
                fillColor = state.surfaceColor,
                radiusPx = dp(11f).toFloat(),
                strokeColor = blendAlpha(state.accentColor, 72),
                strokeWidthPx = max(1, dp(1f))
            )
            setOnClickListener { onOpenDownloads() }
        }

        // Row 1: Status + Overall Batch Count & % + [Pause/Resume] pill
        val topRow = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        val statusPrefix = if (summary.isRunning) "↓ DOWNLOADING" else "❚❚ PAUSED"
        val batchSummary = if (summary.totalCount > 0) {
            "${summary.completedCount}/${summary.totalCount} ch ($overallPct%)"
        } else {
            "${summary.remainingCount} left"
        }
        topRow.addView(
            TextView(context).apply {
                text = "$statusPrefix  •  $batchSummary"
                setTextColor(if (summary.isRunning) state.accentColor else mutedText)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 10f)
                typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
                letterSpacing = 0.04f
                maxLines = 1
                ellipsize = TextUtils.TruncateAt.END
            },
            LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
                rightMargin = dp(6f)
            }
        )

        val toggleBtn = TextView(context).apply {
            text = if (summary.isRunning) "Pause" else "Resume"
            setTextColor(if (summary.isRunning) state.accentColor else Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 10f)
            typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
            setPadding(dp(9f), dp(3f), dp(9f), dp(3f))
            background = if (summary.isRunning) {
                roundedBg(
                    fillColor = blendAlpha(state.accentColor, 34),
                    radiusPx = dp(10f).toFloat()
                )
            } else {
                roundedBg(state.accentColor, dp(10f).toFloat())
            }
            setOnClickListener { onToggleDownloads() }
        }
        topRow.addView(toggleBtn)
        card.addView(topRow)

        // Row 2: Active Series — Chapter + Chapter %
        val chapterRow = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        val activeLabel = if (summary.currentChapterName.isNotEmpty()) {
            "${summary.currentMangaTitle} — ${summary.currentChapterName}"
        } else {
            summary.currentMangaTitle
        }
        chapterRow.addView(
            TextView(context).apply {
                text = activeLabel
                setTextColor(state.textColor)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 11.5f)
                typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
                maxLines = 1
                ellipsize = TextUtils.TruncateAt.END
            },
            LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
                rightMargin = dp(8f)
            }
        )
        chapterRow.addView(
            TextView(context).apply {
                text = "$chapterPct%"
                setTextColor(state.accentColor)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
                typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
            }
        )
        card.addView(
            chapterRow,
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply {
                topMargin = dp(3f)
                bottomMargin = dp(5f)
            }
        )

        // Swapped Dual-Track Progress Bars:
        // 1) Big primary bar = Current Chapter Progress
        card.addView(
            buildProgressBarTrack(
                fraction = summary.chapterProgress,
                heightPx = dp(6f),
                fillColor = state.accentColor,
                trackColor = blendAlpha(state.textColor, 28)
            ),
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                dp(6f)
            )
        )

        // 2) Thin hairline bar underneath = Overall Batch Progress
        card.addView(
            buildProgressBarTrack(
                fraction = summary.overallProgress,
                heightPx = dp(2.5f),
                fillColor = blendAlpha(state.accentColor, 170),
                trackColor = blendAlpha(state.textColor, 18)
            ),
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                dp(2.5f)
            ).apply {
                topMargin = dp(3f)
            }
        )

        return card
    }

    private fun buildProgressBarTrack(
        fraction: Float,
        heightPx: Int,
        fillColor: Int,
        trackColor: Int
    ): View {
        val clamped = fraction.coerceIn(0f, 1f)
        val radius = heightPx / 2f
        val bar = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            background = roundedBg(trackColor, radius)
        }
        val fillWeight = if (clamped > 0f) max(0.02f, clamped) else 0f
        if (fillWeight > 0f) {
            bar.addView(
                View(context).apply {
                    background = roundedBg(fillColor, radius)
                },
                LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, fillWeight)
            )
        }
        val remWeight = (1f - fillWeight).coerceAtLeast(0f)
        if (remWeight > 0f) {
            bar.addView(
                View(context),
                LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, remWeight)
            )
        }
        return bar
    }

    private fun buildTagWrapContainer(hGap: Int, vGap: Int): ViewGroup =
        object : ViewGroup(context) {
            override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
                val widthMode = MeasureSpec.getMode(widthMeasureSpec)
                val maxWidth = if (widthMode == MeasureSpec.UNSPECIFIED) {
                    Int.MAX_VALUE
                } else {
                    (MeasureSpec.getSize(widthMeasureSpec) - paddingLeft - paddingRight)
                        .coerceAtLeast(0)
                }
                val childWidthSpec = if (maxWidth == Int.MAX_VALUE) {
                    MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED)
                } else {
                    MeasureSpec.makeMeasureSpec(maxWidth, MeasureSpec.AT_MOST)
                }
                val childHeightSpec = MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED)

                var rowWidth = 0
                var rowHeight = 0
                var totalHeight = 0
                var usedWidth = 0

                for (i in 0 until childCount) {
                    val child = getChildAt(i)
                    if (child.visibility == View.GONE) continue
                    child.measure(childWidthSpec, childHeightSpec)
                    val cw = child.measuredWidth
                    val ch = child.measuredHeight
                    val nextWidth = if (rowWidth == 0) cw else rowWidth + hGap + cw
                    if (rowWidth > 0 && nextWidth > maxWidth) {
                        totalHeight += rowHeight + vGap
                        usedWidth = max(usedWidth, rowWidth)
                        rowWidth = cw
                        rowHeight = ch
                    } else {
                        rowWidth = nextWidth
                        rowHeight = max(rowHeight, ch)
                    }
                }
                totalHeight += rowHeight
                usedWidth = max(usedWidth, rowWidth)

                setMeasuredDimension(
                    resolveSize(usedWidth + paddingLeft + paddingRight, widthMeasureSpec),
                    resolveSize(totalHeight + paddingTop + paddingBottom, heightMeasureSpec)
                )
            }

            override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
                val availRight = (r - l) - paddingRight
                var x = paddingLeft
                var y = paddingTop
                var rowHeight = 0

                for (i in 0 until childCount) {
                    val child = getChildAt(i)
                    if (child.visibility == View.GONE) continue
                    val cw = child.measuredWidth
                    val ch = child.measuredHeight
                    if (x > paddingLeft && x + cw > availRight) {
                        x = paddingLeft
                        y += rowHeight + vGap
                        rowHeight = 0
                    }
                    child.layout(x, y, x + cw, y + ch)
                    x += cw + hGap
                    rowHeight = max(rowHeight, ch)
                }
            }
        }

    private fun buildTagBubble(
        label: String,
        textColor: Int,
        fillColor: Int,
        strokeColor: Int,
        bold: Boolean = false,
        textSizeSp: Float = 9.5f,
        hPadDp: Float = 7.5f,
        vPadDp: Float = 2.5f
    ): TextView = TextView(context).apply {
        text = label
        setTextColor(textColor)
        setTextSize(TypedValue.COMPLEX_UNIT_SP, textSizeSp)
        if (bold) {
            typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
        }
        maxLines = 1
        ellipsize = TextUtils.TruncateAt.END
        setPadding(dp(hPadDp), dp(vPadDp), dp(hPadDp), dp(vPadDp))
        background = roundedBg(
            fillColor = fillColor,
            radiusPx = dp(10f).toFloat(),
            strokeColor = strokeColor,
            strokeWidthPx = max(1, dp(1f))
        )
    }

    private fun buildRoundedCoverFrame(
        coverPath: String?,
        fallbackTitle: String,
        radiusPx: Float,
        state: DualScreenLibraryState
    ): FrameLayout {
        val frame = FrameLayout(context).apply {
            background = roundedBg(
                fillColor = blendAlpha(state.accentColor, 34),
                radiusPx = radiusPx,
                strokeColor = blendAlpha(state.textColor, 26),
                strokeWidthPx = max(1, dp(1f))
            )
            outlineProvider = object : ViewOutlineProvider() {
                override fun getOutline(view: View, outline: Outline) {
                    outline.setRoundRect(0, 0, view.width, view.height, radiusPx)
                }
            }
            clipToOutline = true
        }

        // Subtle fallback initial shown while cover loads or if missing
        val initial = fallbackTitle.trim().firstOrNull()?.uppercaseChar()?.toString() ?: ""
        if (initial.isNotEmpty()) {
            frame.addView(
                TextView(context).apply {
                    text = initial
                    setTextColor(blendAlpha(state.textColor, 90))
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 22f)
                    typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
                    gravity = Gravity.CENTER
                },
                LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
            )
        }

        val imageView = ImageView(context).apply {
            scaleType = ImageView.ScaleType.CENTER_CROP
        }
        frame.addView(
            imageView,
            LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
        )

        if (!coverPath.isNullOrEmpty()) {
            loadCoverInto(imageView, coverPath, dp(180f), dp(260f))
        }
        return frame
    }

    companion object {
        private const val TAG_EMPTY_SHELF = "empty_shelf"
    }

    private fun loadCoverInto(
        imageView: ImageView,
        path: String,
        reqWidth: Int,
        reqHeight: Int
    ) {
        val key = "$path@${reqWidth}x$reqHeight"
        imageView.tag = key
        val cached = coverCache.get(key)
        if (cached != null && !cached.isRecycled) {
            imageView.setImageBitmap(cached)
            return
        }
        if (coverExecutor.isShutdown) return
        coverExecutor.execute {
            val bitmap = decodeCoverBitmap(path, reqWidth, reqHeight) ?: return@execute
            coverCache.put(key, bitmap)
            mainHandler.post {
                if (imageView.tag == key) {
                    imageView.setImageBitmap(bitmap)
                }
            }
        }
    }

    private fun decodeCoverBitmap(path: String, reqWidth: Int, reqHeight: Int): Bitmap? {
        return try {
            val file = File(path)
            if (!file.exists()) return null
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(path, bounds)
            var sampleSize = 1
            val targetW = max(1, reqWidth)
            val targetH = max(1, reqHeight)
            if (bounds.outWidth > 0 && bounds.outHeight > 0) {
                while ((bounds.outWidth / (sampleSize * 2)) >= targetW &&
                    (bounds.outHeight / (sampleSize * 2)) >= targetH
                ) {
                    sampleSize *= 2
                }
            }
            val opts = BitmapFactory.Options().apply {
                inSampleSize = sampleSize
                inPreferredConfig = Bitmap.Config.RGB_565
            }
            BitmapFactory.decodeFile(path, opts) ?: decodeAvifFile(
                sourceFile = file,
                maxDim = max(targetW, targetH) * 2,
                threads = 1
            )
        } catch (_: Throwable) {
            null
        }
    }
}

/**
 * Mode 2: Interactive Chapter List & Resume Controller displayed on the AYN Thor bottom 3.92" screen
 * when MangaDetailsScreen is open on the top screen.
 *
 * Supports tap to open, tap-and-hold (long press) to open an in-presentation chapter action sheet
 * (Select, Mark Read/Unread, Mark Previous Read, Bookmark, Download/Delete, Keep Offline), and
 * full multi-select mode with a docked bulk action bar.
 */
class BottomMangaDetailsChaptersView(
    context: Context,
    private val onOpenChapter: (Int, Int) -> Unit,
    private val onFilterChanged: (String) -> Unit,
    private val onToggleSort: () -> Unit,
    private val onChapterAction: (Int, String, List<Int>) -> Unit
) : FrameLayout(context) {

    private val density = resources.displayMetrics.density
    private fun dp(v: Float): Int = (v * density + 0.5f).toInt()

    private val mainColumn = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
    }

    private val headerContainer = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
        setPadding(dp(12f), dp(10f), dp(12f), dp(8f))
    }

    private val emptyTextView = TextView(context).apply {
        text = "No chapters match the current filter."
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
        gravity = Gravity.CENTER
        setPadding(dp(16f), dp(24f), dp(16f), dp(24f))
        visibility = View.GONE
    }

    private val chapterAdapter = ChapterListAdapter()
    private val listView = ListView(context).apply {
        divider = null
        dividerHeight = 0
        isVerticalScrollBarEnabled = true
        clipToPadding = false
        setPadding(dp(12f), dp(4f), dp(12f), dp(14f))
        adapter = chapterAdapter
    }

    private val selectionActionBar = LinearLayout(context).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        setPadding(dp(10f), dp(8f), dp(10f), dp(10f))
        visibility = View.GONE
    }

    // In-presentation modal action sheet (avoids secondary-display Dialog focus/window issues).
    private val sheetScrim = FrameLayout(context).apply {
        setBackgroundColor(Color.argb(175, 0, 0, 0))
        visibility = View.GONE
        isClickable = true
        isFocusable = false
        setPadding(dp(14f), dp(14f), dp(14f), dp(14f))
        setOnClickListener { dismissActionSheet() }
    }

    private val sheetCard = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
        setPadding(dp(14f), dp(12f), dp(14f), dp(12f))
        isClickable = true // Prevent clicks inside the card from dismissing the scrim.
    }

    private data class HeaderSignature(
        val mangaId: Int,
        val mangaTitle: String,
        val totalCount: Int,
        val unreadCount: Int,
        val resumeChapterId: Int?,
        val resumeLabel: String?,
        val filterMode: String,
        val backgroundColor: Int,
        val surfaceColor: Int,
        val textColor: Int,
        val accentColor: Int,
        val selectionCount: Int,
        val selectionMode: Boolean,
        val showGamepadPrompts: Boolean
    )

    private var lastState: DualScreenDetailsState? = null
    private var lastHeaderSig: HeaderSignature? = null
    private var lastMangaId: Int = -1
    private var selectionMode: Boolean = false
    private val selectedChapterIds = LinkedHashSet<Int>()
    private var pendingConfirmDelete = false

    init {
        mainColumn.addView(
            headerContainer,
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            )
        )
        mainColumn.addView(
            emptyTextView,
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            )
        )
        mainColumn.addView(
            listView,
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f)
        )
        mainColumn.addView(
            selectionActionBar,
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            )
        )
        addView(
            mainColumn,
            LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
        )

        val sheetScroll = ScrollView(context).apply {
            isVerticalScrollBarEnabled = false
            addView(
                sheetCard,
                LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT
                )
            )
        }
        sheetScrim.addView(
            sheetScroll,
            LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
                Gravity.CENTER
            )
        )
        addView(
            sheetScrim,
            LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
        )
    }

    fun updateState(state: DualScreenDetailsState) {
        if (state == lastState) return
        if (lastMangaId != state.mangaId) {
            lastMangaId = state.mangaId
            selectionMode = false
            selectedChapterIds.clear()
            pendingConfirmDelete = false
            dismissActionSheet()
            listView.setSelection(0)
        } else if (selectedChapterIds.isNotEmpty()) {
            // Prune any chapter IDs no longer in the visible list.
            val visibleIds = state.chapters.mapTo(HashSet()) { it.id }
            selectedChapterIds.retainAll(visibleIds)
            if (selectedChapterIds.isEmpty()) {
                selectionMode = false
            }
        }
        lastState = state
        setBackgroundColor(state.backgroundColor)
        renderCurrentState()
    }

    private fun renderCurrentState() {
        val state = lastState ?: return
        val mutedText = blendAlpha(state.textColor, 170)
        val headerSig = HeaderSignature(
            mangaId = state.mangaId,
            mangaTitle = state.mangaTitle,
            totalCount = state.totalCount,
            unreadCount = state.unreadCount,
            resumeChapterId = state.resumeChapterId,
            resumeLabel = state.resumeLabel,
            filterMode = state.filterMode,
            backgroundColor = state.backgroundColor,
            surfaceColor = state.surfaceColor,
            textColor = state.textColor,
            accentColor = state.accentColor,
            selectionCount = selectedChapterIds.size,
            selectionMode = selectionMode,
            showGamepadPrompts = state.showGamepadPrompts
        )
        if (headerSig != lastHeaderSig) {
            lastHeaderSig = headerSig
            rebuildHeader(state, mutedText)
            rebuildSelectionActionBar(state, mutedText)
        }

        if (state.chapters.isEmpty()) {
            emptyTextView.setTextColor(mutedText)
            emptyTextView.visibility = View.VISIBLE
            listView.visibility = View.GONE
            chapterAdapter.submit(state)
        } else {
            emptyTextView.visibility = View.GONE
            listView.visibility = View.VISIBLE
            chapterAdapter.submit(state)
        }
    }

    private fun clearSelection() {
        selectionMode = false
        selectedChapterIds.clear()
        pendingConfirmDelete = false
        lastHeaderSig = null
        renderCurrentState()
    }

    private fun toggleChapterSelection(chapterId: Int) {
        pendingConfirmDelete = false
        if (!selectedChapterIds.add(chapterId)) {
            selectedChapterIds.remove(chapterId)
        }
        if (selectedChapterIds.isEmpty()) {
            selectionMode = false
        } else {
            selectionMode = true
        }
        lastHeaderSig = null
        renderCurrentState()
    }

    private fun enterSelectionWith(chapterId: Int) {
        selectionMode = true
        pendingConfirmDelete = false
        selectedChapterIds.add(chapterId)
        lastHeaderSig = null
        renderCurrentState()
    }

    private fun executeBulkAction(action: String, chapterIds: List<Int>) {
        val state = lastState ?: return
        if (chapterIds.isEmpty()) return
        dismissActionSheet()
        clearSelection()
        onChapterAction(state.mangaId, action, chapterIds)
    }

    private fun rebuildHeader(state: DualScreenDetailsState, mutedText: Int) {
        headerContainer.removeAllViews()

        if (selectionMode) {
            // Selection Header Bar: Clear + Count + All / Unread / Range
            val selTop = LinearLayout(context).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                layoutParams = LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT
                ).apply {
                    bottomMargin = dp(8f)
                }
            }

            val closeBtn = TextView(context).apply {
                text = "✕"
                setTextColor(state.textColor)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
                typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
                setPadding(dp(10f), dp(5f), dp(10f), dp(5f))
                background = roundedBg(state.surfaceColor, dp(12f).toFloat())
                layoutParams = LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT
                ).apply { rightMargin = dp(10f) }
                setOnClickListener { clearSelection() }
            }
            selTop.addView(closeBtn)

            val countTitle = TextView(context).apply {
                text = "${selectedChapterIds.size} selected"
                setTextColor(state.textColor)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
                typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
                layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
            }
            selTop.addView(countTitle)

            headerContainer.addView(selTop)

            val selChipsRow = LinearLayout(context).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                layoutParams = LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT
                )
            }

            fun addSelChip(label: String, onClick: () -> Unit) {
                selChipsRow.addView(
                    TextView(context).apply {
                        text = label
                        setTextColor(state.textColor)
                        setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
                        typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
                        setPadding(dp(10f), dp(5f), dp(10f), dp(5f))
                        background = roundedBg(
                            fillColor = state.surfaceColor,
                            radiusPx = dp(12f).toFloat(),
                            strokeColor = blendAlpha(state.textColor, 30),
                            strokeWidthPx = max(1, dp(1f))
                        )
                        layoutParams = LinearLayout.LayoutParams(
                            ViewGroup.LayoutParams.WRAP_CONTENT,
                            ViewGroup.LayoutParams.WRAP_CONTENT
                        ).apply { rightMargin = dp(6f) }
                        setOnClickListener { onClick() }
                    }
                )
            }

            addSelChip("All") {
                pendingConfirmDelete = false
                selectedChapterIds.clear()
                state.chapters.forEach { selectedChapterIds.add(it.id) }
                lastHeaderSig = null
                renderCurrentState()
            }
            addSelChip("Unread") {
                pendingConfirmDelete = false
                selectedChapterIds.clear()
                state.chapters.filter { !it.isRead }.forEach { selectedChapterIds.add(it.id) }
                if (selectedChapterIds.isEmpty()) selectionMode = false
                lastHeaderSig = null
                renderCurrentState()
            }
            if (selectedChapterIds.size >= 2) {
                addSelChip("Range") {
                    pendingConfirmDelete = false
                    val firstIdx = state.chapters.indexOfFirst { selectedChapterIds.contains(it.id) }
                    val lastIdx = state.chapters.indexOfLast { selectedChapterIds.contains(it.id) }
                    if (firstIdx >= 0 && lastIdx >= firstIdx) {
                        for (i in firstIdx..lastIdx) {
                            selectedChapterIds.add(state.chapters[i].id)
                        }
                        lastHeaderSig = null
                        renderCurrentState()
                    }
                }
            }
            addSelChip("Invert") {
                pendingConfirmDelete = false
                val next = LinkedHashSet<Int>()
                for (c in state.chapters) {
                    if (!selectedChapterIds.contains(c.id)) next.add(c.id)
                }
                selectedChapterIds.clear()
                selectedChapterIds.addAll(next)
                if (selectedChapterIds.isEmpty()) selectionMode = false
                lastHeaderSig = null
                renderCurrentState()
            }

            headerContainer.addView(selChipsRow)
            return
        }

        // Normal Mode Top Bar: Title + Chapter Counts + Resume CTA
        val topRow = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply {
                bottomMargin = dp(8f)
            }
        }
        val titleCol = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
                rightMargin = dp(8f)
            }
        }
        titleCol.addView(
            TextView(context).apply {
                text = state.mangaTitle.ifEmpty { "Chapters" }
                setTextColor(state.textColor)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
                typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
                maxLines = 1
                ellipsize = TextUtils.TruncateAt.END
            }
        )
        titleCol.addView(
            TextView(context).apply {
                text = "${state.totalCount} chapters  •  ${state.unreadCount} unread"
                setTextColor(mutedText)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
                maxLines = 1
            }
        )
        topRow.addView(titleCol)

        val resumeId = state.resumeChapterId
        if (resumeId != null && state.mangaId > 0) {
            val resumeBtn = LinearLayout(context).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                setPadding(
                    dp(12f),
                    dp(6f),
                    dp(if (state.showGamepadPrompts) 9f else 12f),
                    dp(6f)
                )
                background = roundedBg(state.accentColor, dp(16f).toFloat())
                setOnClickListener {
                    onOpenChapter(state.mangaId, resumeId)
                }
            }
            resumeBtn.addView(
                TextView(context).apply {
                    text = state.resumeLabel ?: "Resume"
                    setTextColor(Color.WHITE)
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
                    typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
                }
            )
            if (state.showGamepadPrompts) {
                resumeBtn.addView(
                    TextView(context).apply {
                        text = "X"
                        setTextColor(Color.WHITE)
                        setTextSize(TypedValue.COMPLEX_UNIT_SP, 9.5f)
                        typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
                        gravity = Gravity.CENTER
                        val badgeSize = dp(17f)
                        layoutParams = LinearLayout.LayoutParams(badgeSize, badgeSize).apply {
                            marginStart = dp(7f)
                        }
                        background = GradientDrawable().apply {
                            shape = GradientDrawable.OVAL
                            setColor(Color.argb(72, 0, 0, 0))
                            setStroke(dp(1f), Color.argb(150, 255, 255, 255))
                        }
                    }
                )
            }
            topRow.addView(resumeBtn)
        }
        headerContainer.addView(topRow)

        // Filter Chips + Select + Sort button row
        val filterRow = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            )
        }

        val filters = listOf(
            "all" to "All",
            "unread" to "Unread",
            "downloaded" to "DL"
        )
        for ((key, label) in filters) {
            val selected = state.filterMode == key
            val chip = TextView(context).apply {
                text = label
                setTextColor(if (selected) Color.WHITE else mutedText)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
                typeface = Typeface.create(
                    Typeface.DEFAULT,
                    if (selected) Typeface.BOLD else Typeface.NORMAL
                )
                setPadding(dp(10f), dp(5f), dp(10f), dp(5f))
                background = roundedBg(
                    fillColor = if (selected) state.accentColor else state.surfaceColor,
                    radiusPx = dp(12f).toFloat(),
                    strokeColor = if (selected) Color.TRANSPARENT else blendAlpha(state.textColor, 30),
                    strokeWidthPx = if (selected) 0 else max(1, dp(1f))
                )
                layoutParams = LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT
                ).apply {
                    rightMargin = dp(6f)
                }
                setOnClickListener {
                    onFilterChanged(key)
                }
            }
            filterRow.addView(chip)
        }

        filterRow.addView(
            View(context),
            LinearLayout.LayoutParams(0, 1, 1f)
        )

        if (state.chapters.isNotEmpty()) {
            val selectChip = TextView(context).apply {
                text = "☑ Select"
                setTextColor(state.textColor)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
                typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
                setPadding(dp(9f), dp(5f), dp(9f), dp(5f))
                background = roundedBg(
                    fillColor = state.surfaceColor,
                    radiusPx = dp(12f).toFloat(),
                    strokeColor = blendAlpha(state.textColor, 30),
                    strokeWidthPx = max(1, dp(1f))
                )
                layoutParams = LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT
                ).apply {
                    rightMargin = dp(6f)
                }
                setOnClickListener {
                    selectionMode = true
                    lastHeaderSig = null
                    renderCurrentState()
                }
            }
            filterRow.addView(selectChip)
        }

        val sortChip = TextView(context).apply {
            text = "⇅ Flip"
            setTextColor(state.textColor)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
            typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
            setPadding(dp(9f), dp(5f), dp(9f), dp(5f))
            background = roundedBg(
                fillColor = state.surfaceColor,
                radiusPx = dp(12f).toFloat(),
                strokeColor = blendAlpha(state.textColor, 30),
                strokeWidthPx = max(1, dp(1f))
            )
            setOnClickListener {
                onToggleSort()
            }
        }
        filterRow.addView(sortChip)
        headerContainer.addView(filterRow)
    }

    private fun rebuildSelectionActionBar(state: DualScreenDetailsState, mutedText: Int) {
        selectionActionBar.removeAllViews()
        if (!selectionMode || selectedChapterIds.isEmpty()) {
            selectionActionBar.visibility = View.GONE
            return
        }
        selectionActionBar.visibility = View.VISIBLE
        selectionActionBar.setBackgroundColor(state.surfaceColor)

        val selectedItems = state.chapters.filter { selectedChapterIds.contains(it.id) }
        val selectedIdList = selectedItems.map { it.id }
        val allRead = selectedItems.isNotEmpty() && selectedItems.all { it.isRead }
        val allBookmarked = selectedItems.isNotEmpty() && selectedItems.all { it.isBookmarked }
        val anyDownloaded = selectedItems.any { it.isDownloaded }
        val dangerColor = 0xFFE5534B.toInt()

        fun addBarButton(
            label: String,
            tint: Int = state.textColor,
            fill: Int = blendAlpha(state.textColor, 18),
            onClick: () -> Unit
        ) {
            selectionActionBar.addView(
                TextView(context).apply {
                    text = label
                    setTextColor(tint)
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
                    typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
                    gravity = Gravity.CENTER
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                    setPadding(dp(6f), dp(8f), dp(6f), dp(8f))
                    background = roundedBg(fill, dp(10f).toFloat())
                    layoutParams = LinearLayout.LayoutParams(
                        0,
                        ViewGroup.LayoutParams.WRAP_CONTENT,
                        1f
                    ).apply {
                        leftMargin = dp(3f)
                        rightMargin = dp(3f)
                    }
                    setOnClickListener { onClick() }
                }
            )
        }

        addBarButton(
            label = if (allRead) "Unread" else "✓ Read",
            tint = Color.WHITE,
            fill = state.accentColor
        ) {
            executeBulkAction(if (allRead) "markUnread" else "markRead", selectedIdList)
        }

        addBarButton(label = if (allBookmarked) "★ Unmark" else "★ Mark") {
            executeBulkAction(if (allBookmarked) "unbookmark" else "bookmark", selectedIdList)
        }

        if (state.canDownload) {
            if (state.offlineEnabled) {
                addBarButton(label = "⬇ Offline") {
                    executeBulkAction("keepOffline", selectedIdList)
                }
            } else {
                addBarButton(label = "↓ Server") {
                    executeBulkAction("download", selectedIdList)
                }
            }
        }

        if (anyDownloaded) {
            addBarButton(
                label = if (pendingConfirmDelete) "Confirm!" else "Delete",
                tint = if (pendingConfirmDelete) Color.WHITE else dangerColor,
                fill = if (pendingConfirmDelete) dangerColor else blendAlpha(dangerColor, 34)
            ) {
                if (pendingConfirmDelete) {
                    val dlIds = selectedItems.filter { it.isDownloaded }.map { it.id }
                    executeBulkAction("delete", dlIds)
                } else {
                    pendingConfirmDelete = true
                    rebuildSelectionActionBar(state, mutedText)
                }
            }
        }

        addBarButton(label = "More ⋯") {
            showBulkActionSheet(state, selectedItems)
        }
    }

    private fun showChapterActionSheet(state: DualScreenDetailsState, chapter: DualScreenChapterItem) {
        val statusParts = mutableListOf<String>()
        statusParts.add(if (chapter.isRead) "Read" else "Unread")
        if (chapter.isBookmarked) statusParts.add("Bookmarked")
        if (chapter.isDownloaded) statusParts.add("Downloaded")
        if (chapter.isOnDevice) statusParts.add("On Device")

        val actions = mutableListOf<SheetAction>()
        actions.add(
            SheetAction("☑  Select", isAccent = true) {
                dismissActionSheet()
                enterSelectionWith(chapter.id)
            }
        )
        actions.add(
            SheetAction(if (chapter.isRead) "○  Mark as Unread" else "✓  Mark as Read") {
                executeBulkAction(if (chapter.isRead) "markUnread" else "markRead", listOf(chapter.id))
            }
        )
        actions.add(
            SheetAction("✓✓  Mark Previous as Read") {
                executeBulkAction("markPreviousRead", listOf(chapter.id))
            }
        )
        actions.add(
            SheetAction(if (chapter.isBookmarked) "☆  Remove Bookmark" else "★  Bookmark") {
                executeBulkAction(
                    if (chapter.isBookmarked) "unbookmark" else "bookmark",
                    listOf(chapter.id)
                )
            }
        )
        if (state.offlineEnabled) {
            if (chapter.isOnDevice) {
                actions.add(
                    SheetAction("✕  Remove from Device") {
                        executeBulkAction("removeOffline", listOf(chapter.id))
                    }
                )
            } else if (state.canDownload) {
                actions.add(
                    SheetAction("⬇  Keep Offline") {
                        executeBulkAction("keepOffline", listOf(chapter.id))
                    }
                )
            }
        }
        if (chapter.isDownloaded) {
            actions.add(
                SheetAction("🗑  Delete from Server", isDanger = true, confirmLabel = "Tap again to delete from server") {
                    executeBulkAction("delete", listOf(chapter.id))
                }
            )
        } else if (state.canDownload) {
            actions.add(
                SheetAction("↓  Download to Server") {
                    executeBulkAction("download", listOf(chapter.id))
                }
            )
        }

        renderActionSheet(
            state = state,
            title = chapter.name,
            subtitle = statusParts.joinToString("  •  "),
            actions = actions
        )
    }

    private fun showBulkActionSheet(
        state: DualScreenDetailsState,
        selectedItems: List<DualScreenChapterItem>
    ) {
        val ids = selectedItems.map { it.id }
        val dlIds = selectedItems.filter { it.isDownloaded }.map { it.id }
        val onDeviceIds = selectedItems.filter { it.isOnDevice }.map { it.id }
        val allBookmarked = selectedItems.all { it.isBookmarked }

        val actions = mutableListOf<SheetAction>()
        actions.add(
            SheetAction("✓  Mark Selected as Read") {
                executeBulkAction("markRead", ids)
            }
        )
        actions.add(
            SheetAction("○  Mark Selected as Unread") {
                executeBulkAction("markUnread", ids)
            }
        )
        if (selectedItems.isNotEmpty()) {
            actions.add(
                SheetAction("✓✓  Mark Previous as Read") {
                    executeBulkAction("markPreviousRead", listOf(selectedItems.last().id))
                }
            )
        }
        actions.add(
            SheetAction(if (allBookmarked) "☆  Remove Bookmarks" else "★  Bookmark Selected") {
                executeBulkAction(if (allBookmarked) "unbookmark" else "bookmark", ids)
            }
        )
        if (state.offlineEnabled) {
            if (state.canDownload) {
                actions.add(
                    SheetAction("⬇  Keep Offline (${ids.size})") {
                        executeBulkAction("keepOffline", ids)
                    }
                )
            }
            if (onDeviceIds.isNotEmpty()) {
                actions.add(
                    SheetAction("✕  Remove from Device (${onDeviceIds.size})") {
                        executeBulkAction("removeOffline", onDeviceIds)
                    }
                )
            }
        }
        if (state.canDownload) {
            actions.add(
                SheetAction("↓  Download to Server (${ids.size})") {
                    executeBulkAction("download", ids)
                }
            )
        }
        if (dlIds.isNotEmpty()) {
            actions.add(
                SheetAction(
                    "🗑  Delete from Server (${dlIds.size})",
                    isDanger = true,
                    confirmLabel = "Tap again to delete ${dlIds.size} from server"
                ) {
                    executeBulkAction("delete", dlIds)
                }
            )
        }

        renderActionSheet(
            state = state,
            title = "${selectedItems.size} chapters selected",
            subtitle = "Bulk chapter actions",
            actions = actions
        )
    }

    private data class SheetAction(
        val label: String,
        val isAccent: Boolean = false,
        val isDanger: Boolean = false,
        val confirmLabel: String? = null,
        val onClick: () -> Unit
    )

    private fun renderActionSheet(
        state: DualScreenDetailsState,
        title: String,
        subtitle: String,
        actions: List<SheetAction>
    ) {
        val mutedText = blendAlpha(state.textColor, 170)
        val dangerColor = 0xFFE5534B.toInt()
        sheetCard.removeAllViews()
        sheetCard.background = roundedBg(
            fillColor = state.surfaceColor,
            radiusPx = dp(16f).toFloat(),
            strokeColor = blendAlpha(state.textColor, 36),
            strokeWidthPx = max(1, dp(1f))
        )

        sheetCard.addView(
            TextView(context).apply {
                text = title
                setTextColor(state.textColor)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
                typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
                maxLines = 2
                ellipsize = TextUtils.TruncateAt.END
            }
        )
        if (subtitle.isNotEmpty()) {
            sheetCard.addView(
                TextView(context).apply {
                    text = subtitle
                    setTextColor(mutedText)
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
                    layoutParams = LinearLayout.LayoutParams(
                        ViewGroup.LayoutParams.MATCH_PARENT,
                        ViewGroup.LayoutParams.WRAP_CONTENT
                    ).apply {
                        topMargin = dp(2f)
                        bottomMargin = dp(10f)
                    }
                }
            )
        }

        for (action in actions) {
            var armed = false
            val btn = TextView(context).apply {
                text = action.label
                setTextColor(
                    when {
                        action.isAccent -> state.accentColor
                        action.isDanger -> dangerColor
                        else -> state.textColor
                    }
                )
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
                typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
                setPadding(dp(12f), dp(10f), dp(12f), dp(10f))
                background = roundedBg(
                    fillColor = when {
                        action.isAccent -> blendAlpha(state.accentColor, 30)
                        action.isDanger -> blendAlpha(dangerColor, 26)
                        else -> blendAlpha(state.textColor, 14)
                    },
                    radiusPx = dp(10f).toFloat()
                )
                layoutParams = LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT
                ).apply {
                    bottomMargin = dp(6f)
                }
            }
            btn.setOnClickListener {
                if (action.confirmLabel != null && !armed) {
                    armed = true
                    btn.text = action.confirmLabel
                    btn.setTextColor(Color.WHITE)
                    btn.background = roundedBg(dangerColor, dp(10f).toFloat())
                    return@setOnClickListener
                }
                action.onClick()
            }
            sheetCard.addView(btn)
        }

        sheetCard.addView(
            TextView(context).apply {
                text = "Cancel"
                setTextColor(mutedText)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
                typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
                gravity = Gravity.CENTER
                setPadding(dp(10f), dp(8f), dp(10f), dp(6f))
                setOnClickListener { dismissActionSheet() }
            }
        )

        sheetScrim.visibility = View.VISIBLE
    }

    private fun dismissActionSheet() {
        sheetScrim.visibility = View.GONE
    }

    private class ChapterRowHolder(
        val wrapper: FrameLayout,
        val row: LinearLayout,
        val checkView: TextView,
        val titleView: TextView,
        val metaView: TextView,
        val dlView: TextView,
        val playView: TextView,
        val rowBg: GradientDrawable,
        val dlBg: GradientDrawable
    )

    private inner class ChapterListAdapter : BaseAdapter() {
        private var currentState = DualScreenDetailsState()

        fun submit(state: DualScreenDetailsState) {
            currentState = state
            notifyDataSetChanged()
        }

        override fun getCount(): Int = currentState.chapters.size

        override fun getItem(position: Int): DualScreenChapterItem = currentState.chapters[position]

        override fun getItemId(position: Int): Long = currentState.chapters[position].id.toLong()

        override fun hasStableIds(): Boolean = true

        override fun getView(position: Int, convertView: View?, parent: ViewGroup): View {
            val holder: ChapterRowHolder
            if (convertView == null) {
                val rowBg = GradientDrawable().apply {
                    shape = GradientDrawable.RECTANGLE
                    cornerRadius = dp(10f).toFloat()
                }
                val dlBg = GradientDrawable().apply {
                    shape = GradientDrawable.RECTANGLE
                    cornerRadius = dp(8f).toFloat()
                }

                val checkView = TextView(context).apply {
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
                    typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
                    layoutParams = LinearLayout.LayoutParams(
                        ViewGroup.LayoutParams.WRAP_CONTENT,
                        ViewGroup.LayoutParams.WRAP_CONTENT
                    ).apply {
                        rightMargin = dp(8f)
                    }
                    visibility = View.GONE
                }
                val titleView = TextView(context).apply {
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                }
                val metaView = TextView(context).apply {
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                }
                val leftCol = LinearLayout(context).apply {
                    orientation = LinearLayout.VERTICAL
                    layoutParams = LinearLayout.LayoutParams(
                        0,
                        ViewGroup.LayoutParams.WRAP_CONTENT,
                        1f
                    ).apply {
                        rightMargin = dp(8f)
                    }
                    addView(titleView)
                    addView(metaView)
                }
                val dlView = TextView(context).apply {
                    text = "DL"
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 10f)
                    typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
                    setPadding(dp(6f), dp(3f), dp(6f), dp(3f))
                    background = dlBg
                    layoutParams = LinearLayout.LayoutParams(
                        ViewGroup.LayoutParams.WRAP_CONTENT,
                        ViewGroup.LayoutParams.WRAP_CONTENT
                    ).apply {
                        rightMargin = dp(6f)
                    }
                }
                val playView = TextView(context).apply {
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
                    typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
                }
                val row = LinearLayout(context).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                    setPadding(dp(12f), dp(9f), dp(12f), dp(9f))
                    background = rowBg
                    addView(checkView)
                    addView(leftCol)
                    addView(dlView)
                    addView(playView)
                }
                val wrapper = FrameLayout(context).apply {
                    setPadding(0, 0, 0, dp(5f))
                    addView(
                        row,
                        FrameLayout.LayoutParams(
                            ViewGroup.LayoutParams.MATCH_PARENT,
                            ViewGroup.LayoutParams.WRAP_CONTENT
                        )
                    )
                }
                holder = ChapterRowHolder(
                    wrapper = wrapper,
                    row = row,
                    checkView = checkView,
                    titleView = titleView,
                    metaView = metaView,
                    dlView = dlView,
                    playView = playView,
                    rowBg = rowBg,
                    dlBg = dlBg
                )
                wrapper.tag = holder
            } else {
                holder = convertView.tag as ChapterRowHolder
            }

            val state = currentState
            val chapter = state.chapters[position]
            val isSelected = selectedChapterIds.contains(chapter.id)
            val mutedText = blendAlpha(state.textColor, 170)
            val rowTextColor = if (chapter.isRead) blendAlpha(state.textColor, 115) else state.textColor
            val rowFill = when {
                isSelected -> blendAlpha(state.accentColor, 58)
                chapter.isCurrent -> blendAlpha(state.accentColor, 38)
                else -> state.surfaceColor
            }
            val rowStroke = when {
                isSelected || chapter.isCurrent -> state.accentColor
                else -> blendAlpha(state.textColor, 20)
            }

            holder.rowBg.setColor(rowFill)
            holder.rowBg.setStroke(
                max(1, dp(if (isSelected) 2f else if (chapter.isCurrent) 1.5f else 1f)),
                rowStroke
            )

            if (selectionMode) {
                holder.checkView.visibility = View.VISIBLE
                holder.checkView.text = if (isSelected) "☑" else "☐"
                holder.checkView.setTextColor(if (isSelected) state.accentColor else mutedText)
            } else {
                holder.checkView.visibility = View.GONE
            }

            val titlePrefix = if (chapter.isBookmarked) "★ " else ""
            holder.titleView.text = "$titlePrefix${chapter.name}"
            holder.titleView.setTextColor(
                if (isSelected || chapter.isCurrent) state.accentColor else rowTextColor
            )
            holder.titleView.typeface = Typeface.create(
                Typeface.DEFAULT,
                if (!chapter.isRead || chapter.isCurrent || isSelected) Typeface.BOLD else Typeface.NORMAL
            )

            val metaParts = mutableListOf<String>()
            val releaseDate = chapter.releaseDate?.trim().orEmpty()
            if (releaseDate.isNotEmpty()) {
                metaParts.add(releaseDate)
            }
            if (!chapter.scanlator.isNullOrBlank()) {
                metaParts.add(chapter.scanlator)
            }
            if (!chapter.isRead && chapter.lastPageRead > 0) {
                if (chapter.pageCount > 0) {
                    metaParts.add("Page ${chapter.lastPageRead + 1} / ${chapter.pageCount}")
                } else {
                    metaParts.add("Page ${chapter.lastPageRead + 1}")
                }
            } else if (chapter.isRead) {
                metaParts.add("Read")
            }
            if (metaParts.isNotEmpty()) {
                holder.metaView.text = metaParts.joinToString("  •  ")
                holder.metaView.setTextColor(mutedText)
                holder.metaView.visibility = View.VISIBLE
            } else {
                holder.metaView.visibility = View.GONE
            }

            if (chapter.isDownloaded) {
                holder.dlView.setTextColor(state.accentColor)
                holder.dlBg.setColor(blendAlpha(state.accentColor, 34))
                holder.dlView.visibility = View.VISIBLE
            } else {
                holder.dlView.visibility = View.GONE
            }

            if (selectionMode) {
                holder.playView.visibility = View.GONE
            } else {
                holder.playView.visibility = View.VISIBLE
                holder.playView.text = if (chapter.isCurrent) "Next ▶" else "▶"
                holder.playView.setTextColor(if (chapter.isCurrent) state.accentColor else mutedText)
            }

            val mangaId = state.mangaId
            val chapterId = chapter.id
            holder.row.setOnClickListener {
                if (selectionMode) {
                    toggleChapterSelection(chapterId)
                } else {
                    onOpenChapter(mangaId, chapterId)
                }
            }
            holder.row.setOnLongClickListener { view ->
                view.performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
                if (selectionMode) {
                    if (!selectedChapterIds.contains(chapterId)) {
                        toggleChapterSelection(chapterId)
                    }
                    val sel = state.chapters.filter { selectedChapterIds.contains(it.id) }
                    if (sel.isNotEmpty()) {
                        showBulkActionSheet(state, sel)
                    }
                } else {
                    showChapterActionSheet(state, chapter)
                }
                true
            }

            return holder.wrapper
        }
    }
}

class BottomPageOverviewView(
    context: Context,
    private val onPanelTapped: (Int) -> Unit,
    private val onNavigate: (String) -> Unit,
    private val onToggleGuided: () -> Unit
) : View(context) {

    private enum class BottomDisplayMode {
        NORMAL,
        DIM,
        BLACKOUT
    }

    private companion object {
        const val PREFS_NAME = "tsumiru_dual_screen"
        const val KEY_BOTTOM_DIMMED = "bottom_reader_dimmed"
        const val FEEDBACK_DURATION_MS = 1800L
    }

    private val density = resources.displayMetrics.density
    private val touchSlop = ViewConfiguration.get(context).scaledTouchSlop.toFloat()
    private val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    private var state = DualScreenReaderState()
    private var bitmapKey: String? = null
    private var pageBitmap: Bitmap? = null

    private var displayMode: BottomDisplayMode =
        if (prefs.getBoolean(KEY_BOTTOM_DIMMED, false)) {
            BottomDisplayMode.DIM
        } else {
            BottomDisplayMode.NORMAL
        }

    private var feedbackText: String? = null
    private val clearFeedbackRunnable = Runnable {
        feedbackText = null
        invalidate()
    }

    private var formattedTime: String = ""
    private var batteryPercent: Int = -1
    private var batteryCharging: Boolean = false
    private var receiverRegistered: Boolean = false

    private val statusReceiver = object : BroadcastReceiver() {
        override fun onReceive(ctx: Context?, intent: Intent?) {
            if (intent?.action == Intent.ACTION_BATTERY_CHANGED) {
                refreshClockAndBattery(intent)
            } else {
                refreshClockAndBattery(null)
            }
            invalidate()
        }
    }

    private val imageRect = RectF()
    private val panelScreenRects = mutableListOf<RectF>()
    private val guidedToggleRect = RectF()
    private val dimToggleRect = RectF()

    private val bitmapPaint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
    private val scrimPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.argb(145, 0, 0, 0)
        style = Paint.Style.FILL
    }
    private val nightDimPaint = Paint().apply {
        color = Color.argb(175, 0, 0, 0)
        style = Paint.Style.FILL
    }
    private val inactivePanelStrokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = 1.5f * density
    }
    private val activePanelGlowPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = 5.0f * density
    }
    private val activePanelStrokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = 2.5f * density
    }
    private val badgeBgPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.FILL
    }
    private val badgeTextPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.WHITE
        textSize = 11f * density
        typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
        textAlign = Paint.Align.CENTER
    }
    private val pillBgPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.argb(215, 18, 20, 32)
        style = Paint.Style.FILL
    }
    private val pillTextPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.WHITE
        textSize = 12f * density
        typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
    }
    private val toggleChipPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.FILL
    }
    private val moonIconPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.FILL
    }
    private val sourceChipPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.FILL
    }
    private val sourceTextPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.WHITE
        textSize = 10.5f * density
        typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
    }
    private val clockPillBgPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.argb(150, 14, 16, 26)
        style = Paint.Style.FILL
    }
    private val clockTextPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.argb(215, 255, 255, 255)
        textSize = 10.5f * density
        typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
    }
    private val batteryStrokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = 1.1f * density
    }
    private val batteryFillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.FILL
    }
    private val feedbackBgPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.argb(210, 22, 24, 36)
        style = Paint.Style.FILL
    }
    private val feedbackTextPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.argb(235, 255, 255, 255)
        textSize = 11.5f * density
        typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
        textAlign = Paint.Align.CENTER
    }

    private var downX = 0f
    private var downY = 0f
    private var isDragging = false

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        refreshClockAndBattery(null)
        if (!receiverRegistered) {
            val filter = IntentFilter().apply {
                addAction(Intent.ACTION_TIME_TICK)
                addAction(Intent.ACTION_TIME_CHANGED)
                addAction(Intent.ACTION_TIMEZONE_CHANGED)
                addAction(Intent.ACTION_BATTERY_CHANGED)
            }
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    context.registerReceiver(statusReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
                } else {
                    @Suppress("UnspecifiedRegisterReceiverFlag")
                    context.registerReceiver(statusReceiver, filter)
                }
                receiverRegistered = true
            } catch (_: Throwable) {
                receiverRegistered = false
            }
        }
    }

    override fun onDetachedFromWindow() {
        removeCallbacks(clearFeedbackRunnable)
        if (receiverRegistered) {
            try {
                context.unregisterReceiver(statusReceiver)
            } catch (_: Throwable) {
            }
            receiverRegistered = false
        }
        super.onDetachedFromWindow()
    }

    private fun refreshClockAndBattery(batteryIntent: Intent?) {
        formattedTime = try {
            DateFormat.getTimeFormat(context).format(Date())
        } catch (_: Throwable) {
            ""
        }
        val intent = batteryIntent ?: try {
            context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        } catch (_: Throwable) {
            null
        }
        if (intent != null) {
            val level = intent.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
            val scale = intent.getIntExtra(BatteryManager.EXTRA_SCALE, -1)
            if (level >= 0 && scale > 0) {
                batteryPercent = ((level * 100f) / scale.toFloat()).toInt().coerceIn(0, 100)
            }
            val status = intent.getIntExtra(BatteryManager.EXTRA_STATUS, -1)
            batteryCharging = status == BatteryManager.BATTERY_STATUS_CHARGING ||
                status == BatteryManager.BATTERY_STATUS_FULL
        }
    }

    private fun showFeedback(message: String) {
        feedbackText = message
        removeCallbacks(clearFeedbackRunnable)
        postDelayed(clearFeedbackRunnable, FEEDBACK_DURATION_MS)
        invalidate()
    }

    private fun cycleDisplayMode() {
        when (displayMode) {
            BottomDisplayMode.NORMAL -> {
                displayMode = BottomDisplayMode.DIM
                prefs.edit().putBoolean(KEY_BOTTOM_DIMMED, true).apply()
                showFeedback("Bottom screen: Dim • Tap moon again to turn off")
            }
            BottomDisplayMode.DIM -> {
                displayMode = BottomDisplayMode.BLACKOUT
                showFeedback("Screen off • Tap anywhere to wake")
            }
            BottomDisplayMode.BLACKOUT -> {
                displayMode = BottomDisplayMode.NORMAL
                prefs.edit().putBoolean(KEY_BOTTOM_DIMMED, false).apply()
                showFeedback("Bottom screen: Bright")
            }
        }
    }

    fun updateState(newState: DualScreenReaderState) {
        state = newState
        invalidate()
    }

    fun setPageBitmap(key: String?, bitmap: Bitmap?) {
        bitmapKey = key
        pageBitmap = bitmap
        invalidate()
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val w = width.toFloat()
        val h = height.toFloat()
        if (w <= 0f || h <= 0f) return

        // Pure OLED blackout mode: render nothing except an optional brief wake hint.
        if (displayMode == BottomDisplayMode.BLACKOUT) {
            canvas.drawColor(Color.BLACK)
            panelScreenRects.clear()
            guidedToggleRect.setEmpty()
            dimToggleRect.setEmpty()
            drawFeedbackPill(canvas, w, h)
            return
        }

        canvas.drawColor(state.backgroundColor)

        panelScreenRects.clear()
        val bmp = pageBitmap
        if (bmp != null && !bmp.isRecycled && bmp.width > 0 && bmp.height > 0) {
            val scale = min(w / bmp.width.toFloat(), h / bmp.height.toFloat())
            val drawW = bmp.width * scale
            val drawH = bmp.height * scale
            val left = (w - drawW) * 0.5f
            val top = (h - drawH) * 0.5f
            imageRect.set(left, top, left + drawW, top + drawH)
            canvas.drawBitmap(bmp, null, imageRect, bitmapPaint)

            for (p in state.panels) {
                panelScreenRects.add(
                    RectF(
                        imageRect.left + p.left * imageRect.width(),
                        imageRect.top + p.top * imageRect.height(),
                        imageRect.left + p.right * imageRect.width(),
                        imageRect.top + p.bottom * imageRect.height()
                    )
                )
            }

            if (state.guidedEnabled && panelScreenRects.isNotEmpty()) {
                val activeIdx = state.panelIndex.coerceIn(0, panelScreenRects.size - 1)
                val activeRect = panelScreenRects[activeIdx]

                // Draw 4 surrounding scrim rects to dim everything outside the active panel.
                if (activeRect.top > imageRect.top) {
                    canvas.drawRect(
                        imageRect.left,
                        imageRect.top,
                        imageRect.right,
                        activeRect.top,
                        scrimPaint
                    )
                }
                if (activeRect.bottom < imageRect.bottom) {
                    canvas.drawRect(
                        imageRect.left,
                        activeRect.bottom,
                        imageRect.right,
                        imageRect.bottom,
                        scrimPaint
                    )
                }
                if (activeRect.left > imageRect.left) {
                    canvas.drawRect(
                        imageRect.left,
                        activeRect.top,
                        activeRect.left,
                        activeRect.bottom,
                        scrimPaint
                    )
                }
                if (activeRect.right < imageRect.right) {
                    canvas.drawRect(
                        activeRect.right,
                        activeRect.top,
                        imageRect.right,
                        activeRect.bottom,
                        scrimPaint
                    )
                }

                val accent = state.accentColor
                inactivePanelStrokePaint.color = Color.argb(
                    110,
                    Color.red(accent),
                    Color.green(accent),
                    Color.blue(accent)
                )
                val cornerRadius = 4f * density

                for (i in panelScreenRects.indices) {
                    val r = panelScreenRects[i]
                    if (i != activeIdx) {
                        canvas.drawRoundRect(r, cornerRadius, cornerRadius, inactivePanelStrokePaint)
                    }
                    // Draw small panel reading-order number badge in top-right corner of each panel.
                    if (panelScreenRects.size > 1) {
                        val badgeRadius = 9f * density
                        val cx = (r.right - badgeRadius - 4f * density).coerceAtLeast(r.left + badgeRadius)
                        val cy = (r.top + badgeRadius + 4f * density).coerceAtMost(r.bottom - badgeRadius)
                        badgeBgPaint.color = if (i == activeIdx) {
                            accent
                        } else {
                            Color.argb(170, 20, 22, 34)
                        }
                        canvas.drawCircle(cx, cy, badgeRadius, badgeBgPaint)
                        val textY = cy - (badgeTextPaint.descent() + badgeTextPaint.ascent()) * 0.5f
                        canvas.drawText("${i + 1}", cx, textY, badgeTextPaint)
                    }
                }

                activePanelGlowPaint.color = Color.argb(
                    95,
                    Color.red(accent),
                    Color.green(accent),
                    Color.blue(accent)
                )
                activePanelStrokePaint.color = accent
                canvas.drawRoundRect(activeRect, cornerRadius, cornerRadius, activePanelGlowPaint)
                canvas.drawRoundRect(activeRect, cornerRadius, cornerRadius, activePanelStrokePaint)
            }
        } else {
            imageRect.setEmpty()
        }

        drawClockAndBattery(canvas, w)
        drawStatusBar(canvas, w, h)

        if (displayMode == BottomDisplayMode.DIM) {
            canvas.drawRect(0f, 0f, w, h, nightDimPaint)
            // Keep the crescent moon button gently discernible in dark rooms.
            if (!dimToggleRect.isEmpty) {
                drawCrescentMoon(
                    canvas,
                    dimToggleRect.centerX(),
                    dimToggleRect.centerY(),
                    5.2f * density,
                    Color.argb(170, 255, 224, 130)
                )
            }
        }

        drawFeedbackPill(canvas, w, h)
    }

    private fun drawClockAndBattery(canvas: Canvas, w: Float) {
        if (formattedTime.isEmpty() && batteryPercent < 0) return
        val hasTime = formattedTime.isNotEmpty()
        val hasBattery = batteryPercent >= 0

        val padH = 9f * density
        val pillH = 22f * density
        val iconW = 13.5f * density
        val iconH = 7.5f * density
        val nubW = 1.8f * density
        val gap = 6f * density

        val timeText = if (hasTime) formattedTime else ""
        val batteryText = if (hasBattery) "$batteryPercent%" else ""
        val sepText = if (hasTime && hasBattery) " • " else ""

        val timeW = if (hasTime) clockTextPaint.measureText(timeText) else 0f
        val sepW = if (sepText.isNotEmpty()) clockTextPaint.measureText(sepText) else 0f
        val batTextW = if (hasBattery) clockTextPaint.measureText(batteryText) else 0f
        val batIconTotalW = if (hasBattery) gap + iconW + nubW else 0f

        val totalW = padH * 2 + timeW + sepW + batTextW + batIconTotalW
        val pillRight = w - 10f * density
        val pillTop = 10f * density
        val pillLeft = pillRight - totalW
        val pillRect = RectF(pillLeft, pillTop, pillRight, pillTop + pillH)

        canvas.drawRoundRect(pillRect, pillH * 0.5f, pillH * 0.5f, clockPillBgPaint)

        val textY = pillRect.centerY() - (clockTextPaint.descent() + clockTextPaint.ascent()) * 0.5f
        var cursorX = pillLeft + padH
        if (hasTime) {
            clockTextPaint.color = Color.argb(215, 255, 255, 255)
            canvas.drawText(timeText, cursorX, textY, clockTextPaint)
            cursorX += timeW
        }
        if (sepText.isNotEmpty()) {
            clockTextPaint.color = Color.argb(125, 255, 255, 255)
            canvas.drawText(sepText, cursorX, textY, clockTextPaint)
            cursorX += sepW
        }
        if (hasBattery) {
            val batColor = when {
                batteryCharging -> Color.argb(230, 74, 222, 128)
                batteryPercent <= 15 -> Color.argb(235, 248, 113, 113)
                else -> Color.argb(215, 255, 255, 255)
            }
            clockTextPaint.color = batColor
            canvas.drawText(batteryText, cursorX, textY, clockTextPaint)
            cursorX += batTextW + gap

            val iconTop = pillRect.centerY() - iconH * 0.5f
            val bodyRect = RectF(cursorX, iconTop, cursorX + iconW, iconTop + iconH)
            batteryStrokePaint.color = Color.argb(165, Color.red(batColor), Color.green(batColor), Color.blue(batColor))
            canvas.drawRoundRect(bodyRect, 1.8f * density, 1.8f * density, batteryStrokePaint)

            // Terminal nub on right side of battery icon.
            val nubTop = pillRect.centerY() - iconH * 0.24f
            val nubBottom = pillRect.centerY() + iconH * 0.24f
            batteryFillPaint.color = batteryStrokePaint.color
            canvas.drawRoundRect(
                RectF(bodyRect.right + 0.6f * density, nubTop, bodyRect.right + nubW, nubBottom),
                0.8f * density,
                0.8f * density,
                batteryFillPaint
            )

            // Proportional charge level fill.
            val inset = 1.6f * density
            val maxFillW = (iconW - inset * 2).coerceAtLeast(0f)
            val fillW = maxFillW * (batteryPercent / 100f)
            if (fillW > 0.5f) {
                batteryFillPaint.color = batColor
                canvas.drawRoundRect(
                    RectF(
                        bodyRect.left + inset,
                        bodyRect.top + inset,
                        bodyRect.left + inset + fillW,
                        bodyRect.bottom - inset
                    ),
                    0.9f * density,
                    0.9f * density,
                    batteryFillPaint
                )
            }
        }
    }

    private fun drawCrescentMoon(
        canvas: Canvas,
        cx: Float,
        cy: Float,
        radius: Float,
        color: Int
    ) {
        val outer = Path().apply { addCircle(cx, cy, radius, Path.Direction.CW) }
        val cutout = Path().apply {
            addCircle(cx + radius * 0.45f, cy - radius * 0.35f, radius * 0.86f, Path.Direction.CW)
        }
        val crescent = Path()
        crescent.op(outer, cutout, Path.Op.DIFFERENCE)
        moonIconPaint.color = color
        canvas.drawPath(crescent, moonIconPaint)
    }

    private fun drawFeedbackPill(canvas: Canvas, w: Float, h: Float) {
        val msg = feedbackText ?: return
        val padH = 14f * density
        val pillH = 26f * density
        val textW = feedbackTextPaint.measureText(msg)
        val pillW = textW + padH * 2
        val left = (w - pillW) * 0.5f
        val top = if (displayMode == BottomDisplayMode.BLACKOUT) {
            (h - pillH) * 0.5f
        } else {
            12f * density
        }
        val rect = RectF(left, top, left + pillW, top + pillH)
        canvas.drawRoundRect(rect, pillH * 0.5f, pillH * 0.5f, feedbackBgPaint)
        val textY = rect.centerY() - (feedbackTextPaint.descent() + feedbackTextPaint.ascent()) * 0.5f
        canvas.drawText(msg, rect.centerX(), textY, feedbackTextPaint)
    }

    private fun drawStatusBar(canvas: Canvas, w: Float, h: Float) {
        guidedToggleRect.setEmpty()
        dimToggleRect.setEmpty()
        if (state.pageCount <= 0) return
        val pageLabel = buildString {
            append("${state.pageIndex + 1} / ${state.pageCount}")
            if (state.guidedEnabled && state.panels.isNotEmpty()) {
                val pIdx = (state.panelIndex + 1).coerceIn(1, state.panels.size)
                append("  •  Panel $pIdx / ${state.panels.size}")
            }
        }
        val sourceLabel = if (state.guidedEnabled && state.panels.isNotEmpty()) {
            state.panelSource?.takeIf { it.isNotEmpty() }
        } else {
            null
        }
        val toggleLabel = if (state.guidedEnabled) "Guided ON" else "Guided OFF"

        val padH = 12f * density
        val barHeight = 28f * density
        val chipPadH = 10f * density
        val sourcePadH = 7f * density
        val gap = 7f * density
        val dimChipW = 24f * density

        val pageTextW = pillTextPaint.measureText(pageLabel)
        val sourceChipW = if (sourceLabel != null) {
            sourceTextPaint.measureText(sourceLabel) + sourcePadH * 2
        } else {
            0f
        }
        val toggleTextW = pillTextPaint.measureText(toggleLabel)
        val chipW = toggleTextW + chipPadH * 2
        val totalW = padH + pageTextW +
            (if (sourceLabel != null) gap + sourceChipW else 0f) +
            gap + chipW +
            gap * 0.75f + dimChipW + 5f * density

        val barLeft = (w - totalW) * 0.5f
        val barBottom = h - 10f * density
        val barTop = barBottom - barHeight
        val barRect = RectF(barLeft, barTop, barLeft + totalW, barBottom)

        canvas.drawRoundRect(barRect, barHeight * 0.5f, barHeight * 0.5f, pillBgPaint)

        val textY = barRect.centerY() - (pillTextPaint.descent() + pillTextPaint.ascent()) * 0.5f
        canvas.drawText(pageLabel, barLeft + padH, textY, pillTextPaint)

        var cursorX = barLeft + padH + pageTextW + gap
        if (sourceLabel != null) {
            val isServerAi = sourceLabel.equals("AI", ignoreCase = true)
            val isLocalAi = sourceLabel.equals("Local AI", ignoreCase = true)
            val isAiLoading = sourceLabel.startsWith("AI", ignoreCase = true) && !isServerAi
            sourceChipPaint.color = when {
                isServerAi -> Color.argb(220, 16, 155, 110)
                isLocalAi -> Color.argb(220, 14, 138, 156)
                isAiLoading -> Color.argb(195, 42, 118, 175)
                else -> Color.argb(185, 120, 96, 52)
            }
            val srcTop = barTop + 4f * density
            val srcBottom = barBottom - 4f * density
            val srcRect = RectF(cursorX, srcTop, cursorX + sourceChipW, srcBottom)
            val srcRadius = (srcBottom - srcTop) * 0.5f
            canvas.drawRoundRect(srcRect, srcRadius, srcRadius, sourceChipPaint)
            val srcTextY = srcRect.centerY() - (sourceTextPaint.descent() + sourceTextPaint.ascent()) * 0.5f
            canvas.drawText(sourceLabel, cursorX + sourcePadH, srcTextY, sourceTextPaint)
            cursorX += sourceChipW + gap
        }

        val chipLeft = cursorX
        val chipTop = barTop + 3f * density
        val chipBottom = barBottom - 3f * density
        guidedToggleRect.set(chipLeft, chipTop, chipLeft + chipW, chipBottom)

        val accent = state.accentColor
        toggleChipPaint.color = if (state.guidedEnabled) {
            accent
        } else {
            Color.argb(140, 60, 64, 82)
        }
        val chipRadius = (chipBottom - chipTop) * 0.5f
        canvas.drawRoundRect(guidedToggleRect, chipRadius, chipRadius, toggleChipPaint)
        canvas.drawText(toggleLabel, chipLeft + chipPadH, textY, pillTextPaint)

        // Night Dim / Blackout crescent moon toggle chip.
        val dimLeft = guidedToggleRect.right + gap * 0.75f
        dimToggleRect.set(dimLeft, chipTop, dimLeft + dimChipW, chipBottom)
        toggleChipPaint.color = if (displayMode == BottomDisplayMode.DIM) {
            Color.argb(215, 86, 78, 150)
        } else {
            Color.argb(140, 60, 64, 82)
        }
        canvas.drawRoundRect(dimToggleRect, chipRadius, chipRadius, toggleChipPaint)
        drawCrescentMoon(
            canvas,
            dimToggleRect.centerX(),
            dimToggleRect.centerY(),
            5.2f * density,
            if (displayMode == BottomDisplayMode.DIM) {
                Color.rgb(255, 224, 130)
            } else {
                Color.argb(225, 255, 255, 255)
            }
        )
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                downX = event.x
                downY = event.y
                isDragging = false
                return true
            }
            MotionEvent.ACTION_MOVE -> {
                if (!isDragging) {
                    val dx = event.x - downX
                    val dy = event.y - downY
                    if (dx * dx + dy * dy > touchSlop * touchSlop) {
                        isDragging = true
                    }
                }
                return true
            }
            MotionEvent.ACTION_UP -> {
                // Tapping anywhere while blacked out wakes the bottom screen without turning pages.
                if (displayMode == BottomDisplayMode.BLACKOUT) {
                    if (!isDragging) {
                        cycleDisplayMode()
                    }
                    return true
                }
                val upX = event.x
                val upY = event.y
                val dx = upX - downX
                val dy = upY - downY
                if (isDragging && abs(dx) > touchSlop * 2f && abs(dx) > abs(dy)) {
                    // Left-to-right page flow: swipe left (dx < 0) advances, swipe right goes back.
                    if (dx < 0) {
                        onNavigate("next")
                    } else {
                        onNavigate("previous")
                    }
                    return true
                }
                handleTap(upX, upY)
                return true
            }
        }
        return super.onTouchEvent(event)
    }

    private fun handleTap(x: Float, y: Float) {
        val hitSlop = 8f * density
        if (!dimToggleRect.isEmpty &&
            x >= dimToggleRect.left - hitSlop &&
            x <= dimToggleRect.right + hitSlop &&
            y >= dimToggleRect.top - hitSlop &&
            y <= dimToggleRect.bottom + hitSlop
        ) {
            cycleDisplayMode()
            return
        }

        if (!guidedToggleRect.isEmpty &&
            x >= guidedToggleRect.left - hitSlop &&
            x <= guidedToggleRect.right + hitSlop &&
            y >= guidedToggleRect.top - hitSlop &&
            y <= guidedToggleRect.bottom + hitSlop
        ) {
            onToggleGuided()
            return
        }

        if (state.guidedEnabled && panelScreenRects.size > 1) {
            // Find the smallest panel containing the tap point (if any) and jump to it.
            var tappedIndex = -1
            var bestArea = Float.MAX_VALUE
            for (i in panelScreenRects.indices) {
                val r = panelScreenRects[i]
                if (r.contains(x, y)) {
                    val area = r.width() * r.height()
                    if (area < bestArea) {
                        bestArea = area
                        tappedIndex = i
                    }
                }
            }
            if (tappedIndex >= 0 && tappedIndex != state.panelIndex) {
                onPanelTapped(tappedIndex)
                return
            }
        }

        // Tapping right half advances (LTR navigation), tapping left half goes back.
        if (x >= width * 0.5f) {
            onNavigate("next")
        } else {
            onNavigate("previous")
        }
    }
}

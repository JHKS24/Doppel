package local.androidrelay.companion.product

import local.androidrelay.companion.UiText

internal object ProductConnectionActions {
    enum class State { CONNECTED, WAITING, PAUSED, DISCONNECTED, OFF }
    enum class Action { PAUSE, RESUME, DISCONNECT, CONNECT, TURN_OFF, TURN_ON }

    fun state(enabled: Boolean, pausedUntilMs: Long, nowMs: Long, linked: Boolean = true, offUntilMs: Long = 0): State = when {
        nowMs < offUntilMs -> State.OFF
        !enabled -> State.DISCONNECTED
        nowMs < pausedUntilMs -> State.PAUSED
        linked -> State.CONNECTED
        else -> State.WAITING
    }

    fun minutesLeft(pausedUntilMs: Long, nowMs: Long): Long = ((pausedUntilMs - nowMs + 59_999) / 60_000).coerceAtLeast(1)

    fun nextMinuteChangeMillis(pausedUntilMs: Long, nowMs: Long): Long? {
        val left = pausedUntilMs - nowMs
        if (left <= 0) return null
        val rest = left % 60_000
        return (if (rest == 0L) 60_000L else rest) + 1
    }

    fun nextRefreshDelay(state: State, pausedUntilMs: Long, nowMs: Long, directConnected: Boolean, lastMacSeen: Long, offUntilMs: Long = 0): Long? = when (state) {
        State.PAUSED -> nextMinuteChangeMillis(pausedUntilMs, nowMs)
        State.OFF -> (offUntilMs - nowMs + 1).takeIf { offUntilMs != Long.MAX_VALUE && it > 0 }
        State.CONNECTED -> if (directConnected) null else ProductConnectionFreshness.localExpiryDelayMillis(lastMacSeen, nowMs)
        else -> null
    }

    data class Frame(val state: State, val display: Display, val nextDelay: Long?)

    fun frame(enabled: Boolean, pausedUntilMs: Long, nowMs: Long, linked: Boolean, directConnected: Boolean, lastMacSeen: Long,
              offUntilMs: Long = 0, offText: String = ""): Frame {
        val state = state(enabled, pausedUntilMs, nowMs, linked, offUntilMs)
        return Frame(state, display(state, minutesLeft(pausedUntilMs, nowMs), offText),
            nextRefreshDelay(state, pausedUntilMs, nowMs, directConnected, lastMacSeen, offUntilMs))
    }

    fun stateText(state: State, minutesLeft: Long, offText: String = ""): String = when (state) {
        State.CONNECTED -> UiText.text("연결됨")
        State.WAITING -> UiText.text("연결이 끊겼어요")
        State.PAUSED -> UiText.format("잠시 멈췄어요, {0}분 남음", minutesLeft)
        State.DISCONNECTED -> UiText.text("연결을 끊어 두었어요")
        State.OFF -> offText.ifBlank { UiText.text("꺼 두었어요") }
    }

    fun actions(state: State): List<Action> = when (state) {
        State.CONNECTED -> listOf(Action.DISCONNECT, Action.PAUSE, Action.TURN_OFF)
        State.WAITING -> listOf(Action.CONNECT, Action.DISCONNECT, Action.PAUSE, Action.TURN_OFF)
        State.PAUSED -> listOf(Action.RESUME, Action.DISCONNECT, Action.TURN_OFF)
        State.DISCONNECTED -> listOf(Action.CONNECT, Action.TURN_OFF)
        State.OFF -> listOf(Action.TURN_ON)
    }

    data class Display(val text: String, val actions: List<Action>)

    fun display(state: State, minutesLeft: Long, offText: String = ""): Display = Display(stateText(state, minutesLeft, offText), actions(state))

    fun ends(action: Action): Boolean = action == Action.DISCONNECT || action == Action.TURN_OFF

    fun label(action: Action): String = when (action) {
        Action.PAUSE -> UiText.text("1시간 멈춤")
        Action.RESUME -> UiText.text("다시 연결")
        Action.DISCONNECT -> UiText.text("연결 끊기")
        Action.CONNECT -> UiText.text("연결하기")
        Action.TURN_OFF -> UiText.text("앱 끄기")
        Action.TURN_ON -> UiText.text("앱 켜기")
    }

    fun undoLabel(): String = UiText.text("다시 연결")

    fun result(action: Action): String = when (action) {
        Action.PAUSE -> UiText.text("1시간 동안 공유를 멈췄어요")
        Action.DISCONNECT -> UiText.text("연결을 끊었어요")
        Action.RESUME, Action.CONNECT -> UiText.text("다시 연결하는 중이에요")
        Action.TURN_OFF -> UiText.text("끌 시간을 골라 주세요")
        Action.TURN_ON -> UiText.text("다시 켜는 중이에요")
    }
}

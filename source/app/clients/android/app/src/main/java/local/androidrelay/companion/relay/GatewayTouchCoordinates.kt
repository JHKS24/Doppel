package local.androidrelay.companion.relay

import java.nio.ByteBuffer
import kotlin.math.roundToInt

internal class GatewayTouchCoordinates(
    private val geometry: () -> Geometry,
    private val captureGeometry: (() -> Geometry?)? = null,
) {
    data class Geometry(val width: Int, val height: Int, val rotation: Int = 0)
    private val rejectedPointers = mutableSetOf<Long>()
    private val acceptedPointers = mutableSetOf<Long>()
    private var acceptedMouseButtons = 0
    private var rejectedMouseButtons = 0

    @Synchronized fun map(bytes: ByteArray): ByteArray? {
        val offset = when (bytes.firstOrNull()?.toInt()) { 2 -> 10; 3 -> 1; else -> return bytes }
        require(bytes.size >= offset + 12) { "invalid" }
        val source = ByteBuffer.wrap(bytes)
        val panContinuation = bytes.size == 32 && bytes[0].toInt() == 2 &&
            source.getLong(2) == 0x41524c595450L && bytes[1].toInt() in 1..3
        val width = source.getShort(offset + 8).toInt() and 0xffff
        val height = source.getShort(offset + 10).toInt() and 0xffff
        val target = if (captureGeometry != null) captureGeometry.invoke() ?: return null else geometry()
        if (width < 2 || height < 2 || target.width < 2 || target.height < 2) return null
        val ending = bytes.size == 32 && bytes[0].toInt() == 2 && bytes[1].toInt() in listOf(1, 3)
        val pointerID = if (bytes.size == 32 && bytes[0].toInt() == 2) source.getLong(2) else 0L
        val ownedEnd = ending && (pointerID in acceptedPointers || (pointerID == -1L && acceptedMouseButtons != 0))
        if ((width < height) != (target.width < target.height) && !ownedEnd) return null
        val outside = source.getInt(offset) !in 0 until width || source.getInt(offset + 4) !in 0 until height
        if (bytes[0].toInt() == 3 && outside) return null
        var admitted = bytes
        if (bytes[0].toInt() == 3 && bytes.size == 21) {
            val buttons = source.getInt(17)
            val admittedButtons = buttons and rejectedMouseButtons.inv()
            if (admittedButtons != buttons) admitted = bytes.copyOf().also { ByteBuffer.wrap(it).putInt(17, admittedButtons) }
        }
        if (bytes[0].toInt() == 2) {
            val id = source.getLong(2)
            val action = bytes[1].toInt()
            val actionButton = if (bytes.size == 32) source.getInt(24) else 0
            val buttons = if (bytes.size == 32) source.getInt(28) else 0
            if (id == -1L && (actionButton or buttons or acceptedMouseButtons or rejectedMouseButtons) != 0) {
                when (action) {
                    0 -> {
                        if (outside) {
                            rejectedMouseButtons = rejectedMouseButtons or (actionButton and acceptedMouseButtons.inv())
                            return null
                        }
                        acceptedMouseButtons = acceptedMouseButtons or actionButton
                        rejectedMouseButtons = rejectedMouseButtons and actionButton.inv()
                    }
                    1 -> {
                        val accepted = actionButton and acceptedMouseButtons != 0
                        rejectedMouseButtons = rejectedMouseButtons and actionButton.inv()
                        if (!accepted) return null
                        acceptedMouseButtons = acceptedMouseButtons and actionButton.inv()
                    }
                    3 -> {
                        val accepted = acceptedMouseButtons != 0
                        acceptedMouseButtons = 0; rejectedMouseButtons = 0
                        if (!accepted) return null
                    }
                    else -> if (acceptedMouseButtons == 0 && buttons != 0) return null
                }
                val admittedButtons = buttons and acceptedMouseButtons
                if (admittedButtons != buttons) admitted = bytes.copyOf().also { ByteBuffer.wrap(it).putInt(28, admittedButtons) }
            } else if (action == 0) {
                if (outside) { rejectedPointers.add(id); return null }
                rejectedPointers.remove(id); acceptedPointers.add(id)
            } else if (id in rejectedPointers) {
                if (action == 1 || action == 3) rejectedPointers.remove(id)
                return null
            } else if (action == 1 || action == 3) { acceptedPointers.remove(id) }
        }
        if (width == target.width && height == target.height && (!outside || panContinuation)) return admitted
        val scale = (target.width - 1).toDouble() / (width - 1) to (target.height - 1).toDouble() / (height - 1)
        val result = admitted.copyOf()
        ByteBuffer.wrap(result).apply {
            val x = (source.getInt(offset) * scale.first).roundToInt()
            val y = (source.getInt(offset + 4) * scale.second).roundToInt()
            putInt(offset, if (panContinuation) x else x.coerceIn(0, target.width - 1))
            putInt(offset + 4, if (panContinuation) y else y.coerceIn(0, target.height - 1))
            putShort(offset + 8, target.width.toShort())
            putShort(offset + 10, target.height.toShort())
        }
        return result
    }
}

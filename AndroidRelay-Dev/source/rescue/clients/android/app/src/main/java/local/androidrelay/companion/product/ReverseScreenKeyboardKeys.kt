package local.androidrelay.companion.product

internal object ReverseScreenKeyboardKeys {
    private val letters = mapOf('a' to 0, 's' to 1, 'd' to 2, 'f' to 3, 'h' to 4, 'g' to 5, 'z' to 6, 'x' to 7,
        'c' to 8, 'v' to 9, 'b' to 11, 'q' to 12, 'w' to 13, 'e' to 14, 'r' to 15, 'y' to 16, 't' to 17,
        'o' to 31, 'u' to 32, 'i' to 34, 'p' to 35, 'l' to 37, 'j' to 38, 'k' to 40, 'n' to 45, 'm' to 46)
    private val basic = mapOf('1' to 18, '2' to 19, '3' to 20, '4' to 21, '6' to 22, '5' to 23, '=' to 24, '9' to 25,
        '7' to 26, '-' to 27, '8' to 28, '0' to 29, ']' to 30, '[' to 33, '\n' to 36, '\'' to 39, ';' to 41,
        '\\' to 42, ',' to 43, '/' to 44, '.' to 47, '\t' to 48, ' ' to 49, '`' to 50, '\b' to 51)
    private val shifted = mapOf('!' to '1', '@' to '2', '#' to '3', '$' to '4', '%' to '5', '^' to '6', '&' to '7',
        '*' to '8', '(' to '9', ')' to '0', '_' to '-', '+' to '=', '{' to '[', '}' to ']', ':' to ';', '"' to '\'',
        '<' to ',', '>' to '.', '?' to '/', '|' to '\\', '~' to '`')
    fun character(value: Char): Pair<Int, Int>? {
        letters[value.lowercaseChar()]?.let { return it to if (value.isUpperCase()) 1 else 0 }
        basic[value]?.let { return it to 0 }
        shifted[value]?.let { return basic.getValue(it) to 1 }
        return null
    }
    fun hardware(code: Int): Int? = when (code) {
        in 29..54 -> letters[('a'.code + code - 29).toChar()]
        in 7..16 -> basic[('0'.code + code - 7).toChar()]
        62 -> 49; 66 -> 36; 67 -> 51; 61 -> 48; 111 -> 53
        21 -> 123; 22 -> 124; 20 -> 125; 19 -> 126
        else -> null
    }
}

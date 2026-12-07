package com.alexgarin.sonalex.player

import com.alexgarin.sonalex.core.AppJson
import com.alexgarin.sonalex.core.Item
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import java.util.UUID

/** Same text as Swift's UUID().uuidString, so ids match across iOS and Android devices. */
fun newEntryId(): String = UUID.randomUUID().toString().uppercase()

@Serializable
data class QueueEntry(
    val id: String,
    val track: Item,
    /**
     * true when the user put this song here on purpose ("Play Next" / "Add to Queue"): it waits in
     * its own queue, ahead of the songs that come up on their own (the rest of the playlist, the
     * station, autoplay…). false for those automatic songs.
     */
    val manual: Boolean = false,
) {
    constructor(track: Item, manual: Boolean = false) : this(newEntryId(), track, manual)
}

@Serializable
enum class RepeatMode {
    @SerialName("off") OFF,
    @SerialName("all") ALL,
    @SerialName("one") ONE;

    val next: RepeatMode get() = when (this) { OFF -> ALL; ALL -> ONE; ONE -> OFF }
    val raw: String get() = name.lowercase()

    companion object {
        fun of(raw: String?): RepeatMode = entries.firstOrNull { it.raw == raw } ?: OFF
    }
}

/** What the playing device shares with the others (Sonalex Connect). Field names = the iOS app's. */
@Serializable
data class ConnectState(
    val queue: List<QueueEntry>,
    val original: List<QueueEntry>? = null,
    val index: Int,
    val isPlaying: Boolean,
    val time: Double,
    val timestamp: Double,
    val duration: Double,
    val shuffle: Boolean,
    val repeatMode: RepeatMode,
    val autoplay: Boolean,
    val source: String? = null,
    val sourceId: String? = null,
    /** The player's volume, carried over when playback moves to another device. */
    val volume: Double? = null,
)

/**
 * An action sent from a remote device to the playing one. Encoded like Swift's synthesized Codable
 * for enums with associated values: `{"play":{}}`, `{"seek":{"_0":12.5}}`,
 * `{"playTracks":{"tracks":[…],"startAt":0,…}}` — so iPhones and Android phones understand each other.
 */
sealed interface ConnectCommand {
    data object Play : ConnectCommand
    data object Pause : ConnectCommand
    data object Toggle : ConnectCommand
    data object Next : ConnectCommand
    data object Previous : ConnectCommand
    data class Seek(val seconds: Double) : ConnectCommand
    data class Jump(val entryId: String) : ConnectCommand
    data class PlayTracks(val tracks: List<Item>, val startAt: Int, val shuffle: Boolean?, val source: String?,
                          val sourceId: String?, val autoplay: Boolean) : ConnectCommand
    data class PlayNext(val tracks: List<Item>) : ConnectCommand
    data class AddToQueue(val tracks: List<Item>) : ConnectCommand
    data class Remove(val ids: List<String>) : ConnectCommand
    data class Move(val from: List<Int>, val to: Int) : ConnectCommand
    data object ClearUpcoming : ConnectCommand
    data object ToggleShuffle : ConnectCommand
    data class SetRepeat(val mode: RepeatMode) : ConnectCommand
    data object ToggleAutoplay : ConnectCommand
    data class SetVolume(val level: Double) : ConnectCommand

    fun toJson(): JsonObject {
        val items = ListSerializer(Item.serializer())
        fun one(name: String, value: JsonElement? = null) = buildJsonObject {
            put(name, if (value == null) JsonObject(emptyMap()) else JsonObject(mapOf("_0" to value)))
        }
        return when (this) {
            Play -> one("play")
            Pause -> one("pause")
            Toggle -> one("toggle")
            Next -> one("next")
            Previous -> one("previous")
            is Seek -> one("seek", JsonPrimitive(seconds))
            is Jump -> one("jump", JsonPrimitive(entryId))
            is PlayTracks -> buildJsonObject {
                put("playTracks", buildJsonObject {
                    put("tracks", AppJson.encodeToJsonElement(items, tracks))
                    put("startAt", startAt)
                    shuffle?.let { put("shuffle", it) }
                    source?.let { put("source", it) }
                    sourceId?.let { put("sourceId", it) }
                    put("autoplay", autoplay)
                })
            }
            is PlayNext -> one("playNext", AppJson.encodeToJsonElement(items, tracks))
            is AddToQueue -> one("addToQueue", AppJson.encodeToJsonElement(items, tracks))
            is Remove -> one("remove", JsonArray(ids.map { JsonPrimitive(it) }))
            is Move -> buildJsonObject {
                put("move", buildJsonObject {
                    put("from", JsonArray(from.map { JsonPrimitive(it) }))
                    put("to", to)
                })
            }
            ClearUpcoming -> one("clearUpcoming")
            ToggleShuffle -> one("toggleShuffle")
            is SetRepeat -> one("setRepeat", JsonPrimitive(mode.raw))
            ToggleAutoplay -> one("toggleAutoplay")
            is SetVolume -> one("setVolume", JsonPrimitive(level))
        }
    }

    companion object {
        fun fromJson(element: JsonElement?): ConnectCommand? = runCatching {
            val obj = element?.jsonObject ?: return null
            val (name, payload) = obj.entries.singleOrNull() ?: return null
            val p = payload as? JsonObject ?: JsonObject(emptyMap())
            val items = ListSerializer(Item.serializer())
            fun first() = p["_0"]
            when (name) {
                "play" -> Play
                "pause" -> Pause
                "toggle" -> Toggle
                "next" -> Next
                "previous" -> Previous
                "seek" -> Seek(first()?.jsonPrimitive?.doubleOrNull ?: return null)
                "jump" -> Jump(first()?.jsonPrimitive?.contentOrNull?.uppercase() ?: return null)
                "playTracks" -> PlayTracks(
                    tracks = AppJson.decodeFromJsonElement(items, p["tracks"] ?: return null),
                    startAt = p["startAt"]?.jsonPrimitive?.intOrNull ?: 0,
                    shuffle = p["shuffle"]?.jsonPrimitive?.booleanOrNull,
                    source = p["source"]?.jsonPrimitive?.contentOrNull,
                    sourceId = p["sourceId"]?.jsonPrimitive?.contentOrNull,
                    autoplay = p["autoplay"]?.jsonPrimitive?.booleanOrNull ?: false,
                )
                "playNext" -> PlayNext(AppJson.decodeFromJsonElement(items, first() ?: return null))
                "addToQueue" -> AddToQueue(AppJson.decodeFromJsonElement(items, first() ?: return null))
                "remove" -> Remove(first()?.jsonArray?.mapNotNull { it.jsonPrimitive.contentOrNull?.uppercase() } ?: return null)
                "move" -> Move(
                    from = p["from"]?.jsonArray?.mapNotNull { it.jsonPrimitive.intOrNull } ?: return null,
                    to = p["to"]?.jsonPrimitive?.intOrNull ?: return null,
                )
                "clearUpcoming" -> ClearUpcoming
                "toggleShuffle" -> ToggleShuffle
                "setRepeat" -> SetRepeat(RepeatMode.of(first()?.jsonPrimitive?.contentOrNull))
                "toggleAutoplay" -> ToggleAutoplay
                "setVolume" -> SetVolume(first()?.jsonPrimitive?.doubleOrNull ?: return null)
                else -> null
            }
        }.getOrNull()
    }
}

/** Ids from iOS are UUID strings: compare without caring about case. */
fun sameId(a: String?, b: String?): Boolean = a != null && b != null && a.equals(b, ignoreCase = true)

/** Saved queue (survives restarts), same shape as the iOS app's. */
@Serializable
data class SavedQueue(
    val queue: List<QueueEntry>,
    val index: Int,
    val shuffle: Boolean,
    val repeatMode: RepeatMode,
    val original: List<QueueEntry>? = null,
    val source: String? = null,
    val sourceId: String? = null,
    val autoplay: Boolean? = null,
)

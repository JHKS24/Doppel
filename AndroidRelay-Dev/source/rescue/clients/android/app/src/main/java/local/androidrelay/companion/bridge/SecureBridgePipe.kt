package local.androidrelay.companion.bridge

import android.os.Bundle
import android.os.Parcel
import android.os.ParcelFileDescriptor
import android.os.Parcelable

internal class SecureBridgePipe(val descriptor: ParcelFileDescriptor) : Parcelable {
    override fun describeContents() = Parcelable.CONTENTS_FILE_DESCRIPTOR
    override fun writeToParcel(out: Parcel, flags: Int) {
        try {
            descriptor.writeToParcel(out, flags or Parcelable.PARCELABLE_WRITE_RETURN_VALUE)
        } finally {
            runCatching { descriptor.close() }
        }
    }

    companion object {
        @JvmField val CREATOR = object : Parcelable.Creator<SecureBridgePipe> {
            override fun createFromParcel(source: Parcel) = SecureBridgePipe(ParcelFileDescriptor.CREATOR.createFromParcel(source))
            override fun newArray(size: Int): Array<SecureBridgePipe?> = arrayOfNulls(size)
        }

        fun receive(reply: Bundle): ParcelFileDescriptor {
            reply.classLoader = SecureBridgePipe::class.java.classLoader
            @Suppress("DEPRECATION")
            return when (val pipe = reply.getParcelable<Parcelable>("pipe")) {
                is SecureBridgePipe -> pipe.descriptor
                is ParcelFileDescriptor -> pipe
                else -> error("secure_pipe_missing")
            }
        }
    }
}

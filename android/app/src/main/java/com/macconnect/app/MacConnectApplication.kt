package com.macconnect.app

import android.app.Application
import android.content.Context
import com.macconnect.app.service.MacConnectRepository

class MacConnectApplication : Application() {

    lateinit var repository: MacConnectRepository
        private set

    override fun onCreate() {
        super.onCreate()
        instance = this
        repository = MacConnectRepository(this)
    }

    companion object {
        @Volatile private var instance: MacConnectApplication? = null

        fun repository(context: Context): MacConnectRepository {
            val app = context.applicationContext as? MacConnectApplication
            if (app != null) return app.repository
            return instance?.repository ?: MacConnectRepository(context.applicationContext)
        }

        fun repositoryOrNull(): MacConnectRepository? = instance?.repository
    }
}

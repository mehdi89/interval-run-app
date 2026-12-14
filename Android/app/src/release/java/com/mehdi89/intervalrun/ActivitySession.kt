package com.mehdi89.intervalrun

import androidx.activity.ComponentActivity

internal fun activitySession(activity: ComponentActivity) = Session.get(activity.application)

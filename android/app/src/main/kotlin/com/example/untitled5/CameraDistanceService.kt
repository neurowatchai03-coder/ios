package com.example.untitled5

import android.app.Service
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.ImageFormat
import android.media.Image
import android.os.Build
import android.os.IBinder
import android.provider.Settings
import android.util.Log
import android.view.Gravity
import android.view.WindowManager
import android.widget.LinearLayout
import android.widget.TextView
import androidx.camera.core.Camera
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.LifecycleRegistry
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.face.FaceDetection
import com.google.mlkit.vision.face.FaceDetector
import com.google.mlkit.vision.face.FaceDetectorOptions
import java.util.concurrent.Executors

class CameraDistanceService : Service(), LifecycleOwner {

    companion object {
        private const val TAG = "CameraDistanceService"
        private const val NOTIFICATION_ID = 9999
        private const val CHANNEL_ID = "camera_distance_channel"

        // Face detection thresholds
        private const val MIN_FACE_SIZE = 0.2f        // Minimum face width (20% of screen)
        private const val SUSTAINED_FRAMES = 3        // Requires 3 frames to trigger
    }

    private lateinit var lifecycleRegistry: LifecycleRegistry
    private lateinit var cameraProvider: ProcessCameraProvider
    private var faceDetector: FaceDetector? = null
    private var camera: Camera? = null

    private var isMonitoring = false
    private var isCurrentlyTooClose = false

    // Face size tracking
    private var lastFaceSize = 0f
    private var consecutiveCloseFaceFrames = 0
    private var consecutiveFarFaceFrames = 0

    private var windowManager: WindowManager? = null
    private var popupView: LinearLayout? = null
    private var isPopupVisible = false
    private var canDrawOverlays = false

    // Frame analysis
    private var frameCount = 0

    override fun onCreate() {
        super.onCreate()
        Log.d(TAG, "═══════════════════════════════════════════════════════════")
        Log.d(TAG, "🎥 CameraDistanceService CREATED")
        Log.d(TAG, "═══════════════════════════════════════════════════════════")

        // Initialize lifecycle
        lifecycleRegistry = LifecycleRegistry(this)
        lifecycleRegistry.currentState = Lifecycle.State.CREATED

        windowManager = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        checkOverlayPermission()
        createNotificationChannel()
        startForegroundNotification()

        // Initialize ML Kit Face Detector
        val options = FaceDetectorOptions.Builder()
            .setPerformanceMode(FaceDetectorOptions.PERFORMANCE_MODE_FAST)
            .setLandmarkMode(FaceDetectorOptions.LANDMARK_MODE_NONE)
            .setClassificationMode(FaceDetectorOptions.CLASSIFICATION_MODE_NONE)
            .build()

        faceDetector = FaceDetection.getClient(options)
        Log.d(TAG, "✅ ML Kit Face Detector initialized")

        // ✅ FIXED: Check permission before attempting camera access
        checkCameraPermission()
    }

    // ✅ NEW: Properly check CAMERA permission
    private fun checkCameraPermission() {
        val hasCameraPermission = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            ContextCompat.checkSelfPermission(this, android.Manifest.permission.CAMERA) ==
                    PackageManager.PERMISSION_GRANTED
        } else {
            true // Pre-Android 6.0
        }

        if (hasCameraPermission) {
            Log.d(TAG, "✅ CAMERA permission is GRANTED - Ready to access camera")
        } else {
            Log.e(TAG, "❌ CAMERA permission DENIED - Cannot start camera. User must grant permission in Settings.")
        }
    }

    private fun checkOverlayPermission() {
        canDrawOverlays = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            Settings.canDrawOverlays(this).also {
                Log.d(TAG, if (it) "✅ SYSTEM_ALERT_WINDOW permission GRANTED"
                else "❌ SYSTEM_ALERT_WINDOW permission DENIED - Grant in Settings")
            }
        } else {
            true
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        Log.d(TAG, "🔄 onStartCommand - starting camera monitoring")
        lifecycleRegistry.currentState = Lifecycle.State.STARTED
        startCameraMonitoring()
        return START_STICKY
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "Camera Distance Detection",
                NotificationManager.IMPORTANCE_LOW
            )
            val manager = getSystemService(NotificationManager::class.java)
            manager?.createNotificationChannel(channel)
        }
    }

    private fun startForegroundNotification() {
        val notification = NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle("NeuroTrack - Camera Monitoring ACTIVE")
            .setContentText("Detecting face distance via camera...")
            .setSmallIcon(android.R.drawable.ic_dialog_info)
            .setOngoing(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .build()

        startForeground(NOTIFICATION_ID, notification)
        Log.d(TAG, "📲 Foreground notification started")
    }

    private fun startCameraMonitoring() {
        if (isMonitoring) return

        // ✅ FIXED: Check permission before attempting to access camera
        val hasCameraPermission = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            ContextCompat.checkSelfPermission(this, android.Manifest.permission.CAMERA) ==
                    PackageManager.PERMISSION_GRANTED
        } else {
            true
        }

        if (!hasCameraPermission) {
            Log.e(TAG, "❌ Cannot start camera - CAMERA permission not granted!")
            Log.e(TAG, "   User must grant permission: Settings → Apps → ScreeBit → Permissions → Camera")
            return
        }

        val cameraProviderFuture = ProcessCameraProvider.getInstance(this)
        cameraProviderFuture.addListener({
            try {
                cameraProvider = cameraProviderFuture.get()
                setupCamera()
                isMonitoring = true
                Log.d(TAG, "✅ Camera monitoring STARTED")
            } catch (e: Exception) {
                Log.e(TAG, "❌ Error initializing camera: ${e.message}")
                Log.e(TAG, "   Stack trace: ${e.stackTraceToString()}")
            }
        }, Executors.newSingleThreadExecutor())
    }

    private fun setupCamera() {
        try {
            // Create image analyzer
            val imageAnalysis = ImageAnalysis.Builder()
                .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
                .build()

            imageAnalysis.setAnalyzer(Executors.newSingleThreadExecutor()) { imageProxy ->
                analyzeFaceFrame(imageProxy)
            }

            // Unbind previous use cases
            cameraProvider.unbindAll()

            // Bind camera for face detection
            val cameraSelector = CameraSelector.Builder()
                .requireLensFacing(CameraSelector.LENS_FACING_FRONT)
                .build()

            camera = cameraProvider.bindToLifecycle(
                this,
                cameraSelector,
                imageAnalysis
            )

            Log.d(TAG, "📷 Front camera bound successfully")

        } catch (e: Exception) {
            Log.e(TAG, "❌ Error setting up camera: ${e.message}")
            Log.e(TAG, "   Stack trace: ${e.stackTraceToString()}")
        }
    }

    private fun analyzeFaceFrame(imageProxy: ImageProxy) {
        try {
            frameCount++
            val image = imageProxy.image

            if (image != null) {
                val inputImage = InputImage.fromMediaImage(image, imageProxy.imageInfo.rotationDegrees)

                faceDetector?.process(inputImage)
                    ?.addOnSuccessListener { faces ->
                        if (faces.isNotEmpty()) {
                            val face = faces[0]  // Use first detected face

                            // Calculate face size as percentage of frame width
                            val frameWidth = inputImage.width.toFloat()
                            val faceWidth = face.boundingBox.width()
                            val faceSize = faceWidth / frameWidth

                            lastFaceSize = faceSize

                            Log.d(TAG, "📡 [$frameCount] Face size: ${"%.2f".format(faceSize * 100)}% | Close: $consecutiveCloseFaceFrames")

                            // Face too close (> 20% of frame width)
                            if (faceSize > MIN_FACE_SIZE) {
                                consecutiveCloseFaceFrames++
                                consecutiveFarFaceFrames = 0

                                Log.d(TAG, "   ✓ CLOSE - counter: $consecutiveCloseFaceFrames / $SUSTAINED_FRAMES needed")

                                if (consecutiveCloseFaceFrames >= SUSTAINED_FRAMES && !isCurrentlyTooClose) {
                                    isCurrentlyTooClose = true
                                    Log.d(TAG, "   🎯 FACE TOO CLOSE! Showing popup...")
                                    showPopup(faceSize)
                                }
                            } else {
                                consecutiveFarFaceFrames++
                                consecutiveCloseFaceFrames = 0

                                Log.d(TAG, "   ✗ FAR - counter: $consecutiveFarFaceFrames / 2 needed to hide")

                                if (consecutiveFarFaceFrames >= 2 && isCurrentlyTooClose) {
                                    isCurrentlyTooClose = false
                                    Log.d(TAG, "   🎯 FACE MOVED AWAY! Dismissing popup...")
                                    dismissPopup()
                                }
                            }
                        } else {
                            // No face detected
                            Log.d(TAG, "📡 [$frameCount] No face detected")
                            consecutiveCloseFaceFrames = 0
                            consecutiveFarFaceFrames++

                            if (consecutiveFarFaceFrames >= 2 && isCurrentlyTooClose) {
                                isCurrentlyTooClose = false
                                dismissPopup()
                            }
                        }
                    }
                    ?.addOnFailureListener { e ->
                        Log.e(TAG, "Face detection error: ${e.message}")
                    }
                    ?.addOnCompleteListener {
                        // Close the imageProxy when done
                        imageProxy.close()
                    }
            } else {
                imageProxy.close()
            }
        } catch (e: Exception) {
            Log.e(TAG, "Error analyzing frame: ${e.message}")
            imageProxy.close()
        }
    }

    private fun showPopup(faceSize: Float) {
        if (isPopupVisible) return

        if (!canDrawOverlays) {
            Log.w(TAG, "❌ SYSTEM_ALERT_WINDOW permission not granted - Cannot show popup")
            Log.w(TAG, "   User must grant permission: Settings → Apps → NeuroTrack → Display over other apps")
            return
        }

        try {
            popupView = LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                setBackgroundColor(0xFFFF5252.toInt())
                setPadding(40, 40, 40, 40)
                gravity = Gravity.CENTER
            }

            val title = TextView(this).apply {
                text = "⚠️ KEEP PHONE AWAY"
                textSize = 18f
                setTextColor(0xFFFFFFFF.toInt())
                gravity = Gravity.CENTER
            }

            val message = TextView(this).apply {
                text = "Face size: ${"%.0f".format(faceSize * 100)}%\nHold at 25-30cm\n\n👁️ Protect Your Eyes"
                textSize = 14f
                setTextColor(0xFFFFFFFF.toInt())
                gravity = Gravity.CENTER
                setPadding(0, 15, 0, 0)
            }

            popupView?.addView(title)
            popupView?.addView(message)

            val params = WindowManager.LayoutParams().apply {
                type = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
                } else {
                    @Suppress("DEPRECATION")
                    WindowManager.LayoutParams.TYPE_PHONE
                }
                format = android.graphics.PixelFormat.RGBA_8888
                flags = WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                        WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
                        WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
                width = 500
                height = 220
                x = 0
                y = 0
                gravity = Gravity.CENTER
            }

            windowManager?.addView(popupView, params)
            isPopupVisible = true
            Log.d(TAG, "✅ POPUP DISPLAYED")

        } catch (e: Exception) {
            Log.e(TAG, "❌ Error showing popup: ${e.message}")
        }
    }

    private fun dismissPopup() {
        try {
            if (isPopupVisible && popupView != null) {
                windowManager?.removeView(popupView)
                popupView = null
                isPopupVisible = false
                Log.d(TAG, "✅ POPUP DISMISSED")
            }
        } catch (e: Exception) {
            Log.e(TAG, "❌ Error dismissing popup: ${e.message}")
        }
    }

    override fun onDestroy() {
        Log.d(TAG, "💀 Service DESTROYED - stopping camera")
        dismissPopup()
        if (::cameraProvider.isInitialized) {
            cameraProvider.unbindAll()
        }
        faceDetector?.close()
        lifecycleRegistry.currentState = Lifecycle.State.DESTROYED
        isMonitoring = false
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    // LifecycleOwner implementation
    override val lifecycle: Lifecycle
        get() = lifecycleRegistry
}
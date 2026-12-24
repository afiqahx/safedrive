import time
import threading
import cv2
import mediapipe as mp
import numpy as np
import requests
import os
from collections import deque
from scipy.spatial import distance
from flask import Flask, Response, jsonify, request
from queue import Queue, Empty, Full

# ==========================================
# 1. CONFIGURATION
# ==========================================

MODEL_PATH = "face_landmarker.task"

EAR_THRESHOLD = 0.20
BLINK_MAX_DURATION = 0.40
DROWSINESS_DURATION = 1.00
MICROSLEEP_DURATION = 1.50

LEFT_EYE = [33, 160, 158, 133, 153, 144]
RIGHT_EYE = [362, 385, 387, 263, 373, 380]

# ==========================================
# VIDEO RECORDING CONFIGURATION
# ==========================================

VIDEO_FPS = 15

PRE_RECORD_SECONDS = 5
POST_RECORD_SECONDS = 5

PRE_BUFFER_SIZE = VIDEO_FPS * PRE_RECORD_SECONDS

VIDEO_DIRECTORY = "recordings"

os.makedirs(VIDEO_DIRECTORY, exist_ok=True)

# Fix: initialize global alert counter
alert_count = 0

# ==========================================
# 2. MEDIAPIPE SETUP
# ==========================================

BaseOptions = mp.tasks.BaseOptions
FaceLandmarker = mp.tasks.vision.FaceLandmarker
FaceLandmarkerOptions = mp.tasks.vision.FaceLandmarkerOptions
VisionRunningMode = mp.tasks.vision.RunningMode

options = FaceLandmarkerOptions(
    base_options=BaseOptions(model_asset_path=MODEL_PATH),
    running_mode=VisionRunningMode.VIDEO,
    num_faces=1,
    output_face_blendshapes=True
)


# ==========================================
# 3. FLASK AND SHARED VARIABLES
# ==========================================

app = Flask(__name__)

latest_frame = None
lock = threading.Lock()
phone_frame_queue = Queue(maxsize=1)

NODE_API_URL = "http://localhost:3000"

session_lock = threading.Lock()

monitoring_session = {
    "tripID": None,
    "userID": None,
    "state": "STOPPED"
}

camera_status = {
    "online": False,
    "fps": 0,
    "ear": 0.0,
    "eye_state": "UNKNOWN",
    "closure_duration": 0.0,
    "status": "OFFLINE",
    "alert_count": 0
}

# ==========================================
# GET MONITORING SESSION FROM NODE.JS
# ==========================================
def check_monitoring_session():

    while True:
        try:
            response = requests.get(
                f"{NODE_API_URL}/camera/session",
                timeout=2
            )

            if response.status_code == 200:
                data = response.json()

                with session_lock:
                    monitoring_session.update({
                        "tripID": data.get("tripID"),
                        "userID": data.get("userID"),
                        "state": data.get("state", "STOPPED")
                    })

        except requests.RequestException as error:
            print("Session connection error:", error)

        time.sleep(1)
# ==========================================
# SAVE EYE-STATE TO NODE.JS / MYSQL
# ==========================================

def save_eye_state(trip_id, eye_state, closure_duration):

    try:
        response = requests.post(
            f"{NODE_API_URL}/trips/{trip_id}/eye-logs",
            json={
                "eyeState": eye_state,
                "closureDuration": closure_duration
            },
            timeout=3
        )

        if response.status_code == 201:
            data = response.json()
            return data.get("logID")

        print("Eye-state save failed:", response.text)

    except requests.exceptions.RequestException as error:
        print("Eye-state connection error:", error)

    return None


# ==========================================
# SAVE DROWSINESS / MICROSLEEP ALERT
# ==========================================

def save_detection_alert(trip_id, alert_type, log_id):

    is_microsleep = alert_type == "Microsleep"

    try:
        response = requests.post(
            f"{NODE_API_URL}/trips/{trip_id}/alerts",
            json={
                "alertType": alert_type,
                "drowsinessLevel": "High" if is_microsleep else "Moderate",
                "message": (
                    "Microsleep detected! Please stop driving safely."
                    if is_microsleep
                    else "Drowsiness detected. Please stay alert."
                ),
                "logID": log_id
            },
            timeout=3
        )

        if response.status_code == 201:
            data = response.json()
            print(f"{alert_type} alert saved successfully!")
            return data.get("alertID")
        else:
            print("Alert save failed:", response.text)

    except requests.exceptions.RequestException as error:
        print("Alert connection error:", error)

        return None

# ==========================================
# UPLOAD ALERT VIDEO TO NODE.JS
# ==========================================

def upload_alert_video(alert_id, video_path):

    try:
        with open(video_path, 'rb') as video_file:

            response = requests.post(
                f"{NODE_API_URL}/alerts/{alert_id}/video",

                files={
                    'video': (
                        os.path.basename(video_path),
                        video_file,
                        'video/mp4'
                    )
                },

                timeout=60
            )

        if response.status_code == 200:
            print(
                f"Microsleep video uploaded successfully! "
                f"Alert ID: {alert_id}"
            )
        else:
            print("Video upload failed:", response.text)

    except requests.RequestException as error:
        print("Video upload connection error:", error)

# ==========================================
# 4. EAR CALCULATION
# ==========================================

def calculate_ear(landmarks, eye_indices, width, height):

    points = [
        np.array([
            landmarks[i].x * width,
            landmarks[i].y * height
        ])
        for i in eye_indices
    ]

    A = distance.euclidean(points[1], points[5])
    B = distance.euclidean(points[2], points[4])
    C = distance.euclidean(points[0], points[3])

    if C == 0:
        return 0.0

    return float((A + B) / (2.0 * C))


# ==========================================
# 5. DETECTION STATUS
# ==========================================

def get_detection_status(duration):

    if duration < BLINK_MAX_DURATION:
        return "BLINKING"

    if duration < DROWSINESS_DURATION:
        return "PROLONGED CLOSURE"

    if duration < MICROSLEEP_DURATION:
        return "DROWSINESS"

    return "MICROSLEEP ALERT"

# ==========================================
# 6. CAMERA AND MEDIAPIPE LOOP
# ==========================================

def camera_loop():

    global latest_frame
    global camera_status
    global alert_count

    print("Waiting for phone camera frames...")

    with lock:
        camera_status.update({
            "online": False,
            "status": "WAITING FOR PHONE",
            "eye_state": "UNKNOWN"
        })

    eye_closed_start = None
    previous_status = "NORMAL"
 
    fps = 0
    frame_counter = 0
    current_closed_log_id = None
    previous_eye_state = None
    fps_start_time = time.monotonic()

    # ==========================================
    # VIDEO RECORDING VARIABLES
    # ==========================================

    pre_buffer = deque(maxlen=PRE_BUFFER_SIZE)

    active_video_writer = None
    active_video_path = None
    active_video_alert_id = None
    last_video_frame_time = 0.0
    VIDEO_FRAME_INTERVAL = 1.0 / VIDEO_FPS
    active_video_end = None

    pending_video_alert_id = None
    

    try:

        with FaceLandmarker.create_from_options(options) as landmarker:

            # FIX: Ensure MediaPipe timestamps always increase
            last_timestamp_ms = 0

            previous_trip_id = None

            while True:
                with session_lock:
                    current_trip_id = monitoring_session["tripID"]
                    current_session_state = monitoring_session["state"]

                is_monitoring = (
                    current_trip_id is not None
                    and current_session_state == "RUNNING"
                )

                # Detect a newly started monitoring session
                if (
                    is_monitoring
                    and current_trip_id != previous_trip_id
                ):
                    alert_count = 0
                    previous_trip_id = current_trip_id

                    pre_buffer.clear()
                    pending_video_alert_id = None

                    with lock:
                        camera_status["alert_count"] = 0

                try:

                    frame = phone_frame_queue.get(timeout=1)

                except Empty:

                    with lock:
                        camera_status["online"] = False
                        camera_status["status"] = "WAITING FOR PHONE"

                    continue

                # Mirror webcam image
                frame = cv2.flip(frame, 1)

                height, width = frame.shape[:2]

                # Convert BGR to RGB
                rgb = cv2.cvtColor(frame, cv2.COLOR_BGR2RGB)

                mp_image = mp.Image(
                    image_format=mp.ImageFormat.SRGB,
                    data=rgb
                )

                # ==================================
                # FIXED MONOTONIC TIMESTAMP
                # ==================================

                timestamp_ms = time.monotonic_ns() // 1_000_000

                if timestamp_ms <= last_timestamp_ms:
                    timestamp_ms = last_timestamp_ms + 1

                last_timestamp_ms = timestamp_ms

                result = landmarker.detect_for_video(
                    mp_image,
                    timestamp_ms
                )

                # Default values
                eye_state = "UNKNOWN"
                status = "NO FACE DETECTED"
                closure_duration = 0.0
                ear = 0.0

                # ==================================
                # FACE DETECTION
                # ==================================

                if result.face_landmarks:

                    landmarks = result.face_landmarks[0]

                    left_ear = calculate_ear(
                        landmarks,
                        LEFT_EYE,
                        width,
                        height
                    )

                    right_ear = calculate_ear(
                        landmarks,
                        RIGHT_EYE,
                        width,
                        height
                    )

                    ear = (left_ear + right_ear) / 2.0

                    eyes_closed = (
                        left_ear < EAR_THRESHOLD
                        and right_ear < EAR_THRESHOLD
                    )

                    now = time.monotonic()

                    if eyes_closed:

                        if eye_closed_start is None:
                            eye_closed_start = now

                        closure_duration = now - eye_closed_start

                        status = get_detection_status(closure_duration)
                        eye_state = "CLOSED"

                    else:

                        eye_closed_start = None
                        closure_duration = 0.0

                        status = "NORMAL"
                        eye_state = "OPEN"

                    # Count only once for each continuous alert
                    if (
                        status == "DROWSINESS"
                        and previous_status not in ["DROWSINESS", "MICROSLEEP ALERT"]
                    ):

                        if is_monitoring:
                            alert_count += 1

                        print("DROWSINESS ALERT DETECTED!")

                        if is_monitoring and current_closed_log_id is not None:
                            save_detection_alert(
                                current_trip_id,
                                "Drowsiness",
                                current_closed_log_id
                            )
                    
                    if (
                        status == "MICROSLEEP ALERT"
                        and previous_status != "MICROSLEEP ALERT"
                    ):

                        if is_monitoring:
                            alert_count += 1

                        print("MICROSLEEP ALERT DETECTED!")

                        if is_monitoring and current_closed_log_id is not None:

                            alert_id = save_detection_alert(
                                current_trip_id,
                                "Microsleep",
                                current_closed_log_id
                            )

                            if alert_id is not None:
                                pending_video_alert_id = alert_id

                    previous_status = status

                else:

                    eye_closed_start = None
                    previous_status = "NO FACE DETECTED"

                # ==================================
                # FPS CALCULATION
                # ==================================

                frame_counter += 1

                elapsed = time.monotonic() - fps_start_time

                if elapsed >= 1.0:

                    fps = round(frame_counter / elapsed)

                    frame_counter = 0
                    fps_start_time = time.monotonic()

                # ==================================
                # DRAW INFORMATION ON FRAME
                # ==================================

                cv2.putText(
                    frame,
                    f"Eye State: {eye_state}",
                    (20, 35),
                    cv2.FONT_HERSHEY_SIMPLEX,
                    0.7,
                    (0, 255, 0) if eye_state == "OPEN" else (0, 0, 255),
                    2
                )

                cv2.putText(
                    frame,
                    f"EAR: {ear:.3f}",
                    (20, 70),
                    cv2.FONT_HERSHEY_SIMPLEX,
                    0.7,
                    (255, 255, 0),
                    2
                )

                cv2.putText(
                    frame,
                    f"Closure: {closure_duration:.2f}s",
                    (20, 105),
                    cv2.FONT_HERSHEY_SIMPLEX,
                    0.7,
                    (255, 255, 0),
                    2
                )

                cv2.putText(
                    frame,
                    f"Status: {status}",
                    (20, 140),
                    cv2.FONT_HERSHEY_SIMPLEX,
                    0.7,
                    (0, 0, 255) if status == "MICROSLEEP ALERT"
                    else (0, 255, 0),
                    2
                )

                cv2.putText(
                    frame,
                    f"FPS: {fps}",
                    (20, 175),
                    cv2.FONT_HERSHEY_SIMPLEX,
                    0.7,
                    (255, 255, 255),
                    2
                )

                # ==================================
                # SAVE EYE-STATE WHEN SESSION RUNNING
                # ==================================

                if is_monitoring and eye_state in ("OPEN", "CLOSED"):

                    if eye_state != previous_eye_state:

                        log_id = save_eye_state(
                            current_trip_id,
                            eye_state.capitalize(),
                            closure_duration
                        )

                        previous_eye_state = eye_state

                        if eye_state == "CLOSED":
                            current_closed_log_id = log_id

                        else:
                            current_closed_log_id = None

                # Reset transition tracking when session is not running.
                elif not is_monitoring:
                    previous_eye_state = None
                    current_closed_log_id = None

                # ==========================================
                # RECORD MICROSLEEP VIDEO
                # ==========================================

                video_now = time.monotonic()

                # Only save video frames at 15 FPS.
                should_save_video_frame = (
                    video_now - last_video_frame_time >= VIDEO_FRAME_INTERVAL
                )

                video_frame = None

                if should_save_video_frame:
                    last_video_frame_time = video_now
                    video_frame = frame.copy()


                # Start recording when a microsleep alert is detected.
                if (
                    pending_video_alert_id is not None
                    and active_video_writer is None
                ):

                    active_video_alert_id = pending_video_alert_id

                    active_video_path = os.path.join(
                        VIDEO_DIRECTORY,
                        f"alert_{active_video_alert_id}.mp4"
                    )

                    fourcc = cv2.VideoWriter_fourcc(*'mp4v')

                    active_video_writer = cv2.VideoWriter(
                        active_video_path,
                        fourcc,
                        VIDEO_FPS,
                        (width, height)
                    )

                    if active_video_writer.isOpened():

                        print(
                            f"Recording microsleep video: "
                            f"Alert {active_video_alert_id}"
                        )

                        # Include the previous 5 seconds.
                        for previous_frame in pre_buffer:
                            active_video_writer.write(previous_frame)

                        # Record another 5 seconds.
                        active_video_end = (
                            video_now + POST_RECORD_SECONDS
                        )

                    else:

                        print("ERROR: Cannot create video recording.")

                        active_video_writer.release()
                        active_video_writer = None

                        active_video_alert_id = None
                        active_video_path = None
                        active_video_end = None

                    pending_video_alert_id = None


                # Write new frames while recording.
                if active_video_writer is not None:

                    if should_save_video_frame:
                        active_video_writer.write(video_frame)

                    # Finish after 5 seconds.
                    if video_now >= active_video_end:

                        active_video_writer.release()

                        print(
                            f"Video recording completed: "
                            f"{active_video_path}"
                        )

                        # Upload in a background thread.
                        threading.Thread(
                            target=upload_alert_video,
                            args=(
                                active_video_alert_id,
                                active_video_path
                            ),
                            daemon=True
                        ).start()

                        active_video_writer = None
                        active_video_path = None
                        active_video_alert_id = None
                        active_video_end = None

                # Maintain the previous 5 seconds when not recording.
                elif should_save_video_frame:

                    pre_buffer.append(video_frame)

                # ==================================
                # UPDATE SHARED CAMERA DATA
                # ==================================

                with lock:

                    camera_status.update({
                        "online": True,
                        "fps": fps,
                        "ear": round(ear, 3),
                        "eye_state": eye_state,
                        "closure_duration": round(closure_duration, 2),
                        "status": status,
                        "alert_count": alert_count
                    })
                    latest_frame = frame.copy()

    except Exception as error:

        print("Camera processing error:", error)

        with lock:
            camera_status["status"] = "PROCESSING ERROR"

    finally:

        with lock:
            camera_status["online"] = False

            if camera_status["status"] != "PROCESSING ERROR":
                camera_status["status"] = "OFFLINE"

        print("Camera stopped.")


# ==========================================
# 7. LIVE VIDEO STREAM
# ==========================================

def generate_frames():

    while True:

        with lock:

            frame = (
                latest_frame.copy()
                if latest_frame is not None
                else None
            )

        if frame is None:

            time.sleep(0.05)
            continue

        success, buffer = cv2.imencode(
            ".jpg",
            frame,
            [cv2.IMWRITE_JPEG_QUALITY, 80]
        )

        if not success:
            continue

        frame_bytes = buffer.tobytes()

        yield (
            b"--frame\r\n"
            b"Content-Type: image/jpeg\r\n"
            b"Content-Length: "
            + str(len(frame_bytes)).encode()
            + b"\r\n\r\n"
            + frame_bytes
            + b"\r\n"
        )


@app.route("/video_feed")
def video_feed():

    return Response(
        generate_frames(),
        mimetype="multipart/x-mixed-replace; boundary=frame",
        headers={
            "Cache-Control": "no-cache, no-store, must-revalidate",
            "Pragma": "no-cache",
            "Access-Control-Allow-Origin": "*"
        }
    )

# ==========================================
# PHONE CAMERA FRAME RECEIVER
# ==========================================

@app.route("/phone/frame", methods=["POST"])
def receive_phone_frame():

    try:
        # Receive JPEG bytes from Flutter.
        frame_bytes = request.get_data()

        if not frame_bytes:
            return jsonify({
                "success": False,
                "message": "No image received"
            }), 400

        # Decode JPEG into OpenCV BGR frame.
        image_array = np.frombuffer(
            frame_bytes,
            dtype=np.uint8
        )

        frame = cv2.imdecode(
            image_array,
            cv2.IMREAD_COLOR
        )

        if frame is None:
            return jsonify({
                "success": False,
                "message": "Invalid image"
            }), 400

        # Resize oversized frames if necessary.
        height, width = frame.shape[:2]

        if width > 640:
            new_height = int(height * 640 / width)

            frame = cv2.resize(
                frame,
                (640, new_height)
            )

        # Replace an older queued frame if necessary.
        try:
            phone_frame_queue.put_nowait(frame)

        except Full:
            try:
                phone_frame_queue.get_nowait()
            except Empty:
                pass

            phone_frame_queue.put_nowait(frame)

        return jsonify({
            "success": True,
            "message": "Phone frame received"
        }), 200

    except Exception as error:

        print("Phone frame error:", error)

        return jsonify({
            "success": False,
            "message": str(error)
        }), 500

# ==========================================
# 8. CAMERA STATUS API
# ==========================================

@app.route('/status', methods=['GET'])
def get_status():
    return jsonify(camera_status)

# ==========================================
# 9. HEALTH CHECK API
# ==========================================

@app.route("/health")
def health_check():

    return jsonify({
        "message": "BLINK Camera API is running!"
    })


# ==========================================
# 10. START SERVER
# ==========================================
if __name__ == "__main__":

    session_thread = threading.Thread(
        target=check_monitoring_session,
        daemon=True
    )

    session_thread.start()

    camera_thread = threading.Thread(
        target=camera_loop,
        daemon=True
    )

    camera_thread.start()

    print("BLINK Camera Server starting...")
    print("Video:  http://localhost:5000/video_feed")
    print("Status: http://localhost:5000/status")
    print("Health: http://localhost:5000/health")

    app.run(
        host="0.0.0.0",
        port=5000,
        debug=False,
        threaded=True,
        use_reloader=False
    )
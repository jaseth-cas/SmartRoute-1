/**
 * SmartRoute AI Vision - MediaPipe FaceMesh (468 Landmarks Reales) + BlazeFace Fallback
 * Motor de visión computacional con Inteligencia Artificial real para cámaras web.
 *
 * Prioridad 1: Google MediaPipe FaceMesh (468 puntos 3D reales: contorno facial, cejas, ojos,
 * puente/base nasal y labios superior/inferior — equivalente directo a Google ML Kit en móvil).
 * Prioridad 2 (Respaldo): Google BlazeFace (SSD MobileNet) si MediaPipe aún está cargando.
 */
(function () {
  let faceMeshModel = null;
  let isFaceMeshLoading = false;
  let isFaceMeshPredicting = false;
  let faceMeshFailed = false;
  let lastFaceMeshVideo = null;

  let blazefaceModel = null;
  let isModelLoading = false;
  let isPredicting = false;

  let lastAiResult = {
    hasFace: false,
    isNoseAligned: false,
    confidence: 0.0,
    faceX: 0.5,
    faceY: 0.5,
    faceWidth: 0.44,
    faceHeight: 0.54,
    imageAspectRatio: 1.333,
    boxLeft: 0.28,
    boxTop: 0.23,
    boxRight: 0.72,
    boxBottom: 0.77,
    geometryJson: "",
    status: "INICIALIZANDO_MODELO_AI",
    timestamp: 0
  };

  let lastFaceBox = null;
  let lastLandmarks = null;
  let sampleCanvas = null;

  let smoothX = 0.5;
  let smoothY = 0.5;
  let smoothW = 0.44;
  let smoothH = 0.54;
  let smoothL = 0.28;
  let smoothT = 0.23;
  let smoothR = 0.72;
  let smoothB = 0.77;
  let smoothLm = null;
  let hasSmoothInit = false;

  // Índices anatómicos estándar de MediaPipe FaceMesh (468 landmarks)
  const MP_FACE_OVAL = [
    10, 338, 297, 332, 284, 251, 389, 356, 454, 323, 361, 288,
    397, 365, 379, 378, 400, 377, 152, 148, 176, 149, 150, 136,
    172, 58, 132, 93, 234, 127, 162, 21, 54, 103, 67, 109
  ];
  const MP_RIGHT_EYE = [33, 246, 161, 160, 159, 158, 157, 173, 133, 155, 154, 153, 145, 144, 163, 7];
  const MP_LEFT_EYE = [362, 398, 384, 385, 386, 387, 388, 466, 263, 249, 390, 373, 374, 380, 381, 382];
  const MP_RIGHT_EYEBROW = [70, 63, 105, 66, 107];
  const MP_LEFT_EYEBROW = [336, 296, 334, 293, 300];
  const MP_NOSE_BRIDGE = [168, 6, 197, 195, 5, 4, 1];
  const MP_NOSE_BOTTOM = [98, 97, 2, 326, 327];
  const MP_UPPER_LIP_TOP = [61, 185, 40, 39, 37, 0, 267, 269, 270, 409, 291];
  const MP_LOWER_LIP_BOTTOM = [61, 146, 91, 181, 84, 17, 314, 405, 321, 375, 291];

  function clamp01(v) {
    return Math.max(0.0, Math.min(1.0, v));
  }

  function pt(x, y) {
    return [Number(clamp01(x).toFixed(4)), Number(clamp01(y).toFixed(4))];
  }

  function lerpPoint(prev, next, alpha) {
    if (!prev) return [next[0], next[1]];
    return [
      prev[0] * (1.0 - alpha) + next[0] * alpha,
      prev[1] * (1.0 - alpha) + next[1] * alpha
    ];
  }

  function mapIndices(lmList, indices) {
    const out = [];
    for (let i = 0; i < indices.length; i++) {
      const p = lmList[indices[i]];
      if (p) out.push(pt(p.x, p.y));
    }
    return out;
  }

  function midpoint(lmList, idxA, idxB) {
    const a = lmList[idxA];
    const b = lmList[idxB];
    if (!a || !b) return null;
    return pt((a.x + b.x) / 2.0, (a.y + b.y) / 2.0);
  }

  // Procesa resultado real de 468 puntos de MediaPipe FaceMesh
  function handleFaceMeshResults(results) {
    isFaceMeshPredicting = false;
    const videoEl = lastFaceMeshVideo;
    const vW = (videoEl && videoEl.videoWidth) ? videoEl.videoWidth : 640;
    const vH = (videoEl && videoEl.videoHeight) ? videoEl.videoHeight : 480;
    const aspect = parseFloat((vW / Math.max(1, vH)).toFixed(4));

    const multi = results && results.multiFaceLandmarks;
    if (!multi || multi.length === 0 || !multi[0] || multi[0].length < 468) {
      lastAiResult = {
        hasFace: false,
        isNoseAligned: false,
        confidence: 0.0,
        faceX: 0.5,
        faceY: 0.5,
        faceWidth: 0.0,
        faceHeight: 0.0,
        imageAspectRatio: aspect,
        boxLeft: 0.28,
        boxTop: 0.23,
        boxRight: 0.72,
        boxBottom: 0.77,
        geometryJson: "",
        status: "SIN_ROSTRO_DETECTADO",
        timestamp: Date.now()
      };
      return;
    }

    const lm = multi[0];
    let minX = 1.0, minY = 1.0, maxX = 0.0, maxY = 0.0;
    for (let i = 0; i < lm.length; i++) {
      const x = clamp01(lm[i].x);
      const y = clamp01(lm[i].y);
      if (x < minX) minX = x;
      if (x > maxX) maxX = x;
      if (y < minY) minY = y;
      if (y > maxY) maxY = y;
    }

    const fW = Math.max(0.05, maxX - minX);
    const fH = Math.max(0.05, maxY - minY);
    const cX = (minX + maxX) / 2.0;
    const cY = (minY + maxY) / 2.0;

    const rEye = midpoint(lm, 33, 133);
    const lEye = midpoint(lm, 362, 263);
    const noseTip = pt(lm[1].x, lm[1].y);
    const mouthCenter = midpoint(lm, 13, 14) || pt(lm[17].x, lm[17].y);

    const distFromCenter = Math.hypot(noseTip[0] - 0.5, noseTip[1] - 0.5);
    const isNoseAligned = distFromCenter <= 0.17;

    // Guardar caja y 6 puntos clave en píxeles para capture_face_sample
    lastFaceBox = {
      x1: minX * vW,
      y1: minY * vH,
      x2: maxX * vW,
      y2: maxY * vH,
      vW: vW,
      vH: vH,
      timestamp: Date.now()
    };
    lastLandmarks = [
      [rEye[0] * vW, rEye[1] * vH],
      [lEye[0] * vW, lEye[1] * vH],
      [noseTip[0] * vW, noseTip[1] * vH],
      [mouthCenter[0] * vW, mouthCenter[1] * vH],
      [lm[234].x * vW, lm[234].y * vH],
      [lm[454].x * vW, lm[454].y * vH]
    ];

    const landmarks = {
      rightEye: rEye,
      leftEye: lEye,
      noseBase: noseTip,
      rightCheek: pt(lm[205].x, lm[205].y),
      leftCheek: pt(lm[425].x, lm[425].y),
      rightEar: pt(lm[234].x, lm[234].y),
      leftEar: pt(lm[454].x, lm[454].y),
      rightMouth: pt(lm[61].x, lm[61].y),
      leftMouth: pt(lm[291].x, lm[291].y),
      bottomMouth: pt(lm[17].x, lm[17].y)
    };

    const contours = {
      face: mapIndices(lm, MP_FACE_OVAL),
      rightEye: mapIndices(lm, MP_RIGHT_EYE),
      leftEye: mapIndices(lm, MP_LEFT_EYE),
      rightEyebrowTop: mapIndices(lm, MP_RIGHT_EYEBROW),
      leftEyebrowTop: mapIndices(lm, MP_LEFT_EYEBROW),
      noseBridge: mapIndices(lm, MP_NOSE_BRIDGE),
      noseBottom: mapIndices(lm, MP_NOSE_BOTTOM),
      upperLipTop: mapIndices(lm, MP_UPPER_LIP_TOP),
      lowerLipBottom: mapIndices(lm, MP_LOWER_LIP_BOTTOM)
    };

    lastAiResult = {
      hasFace: true,
      isNoseAligned: isNoseAligned,
      confidence: 0.985,
      faceX: parseFloat(cX.toFixed(4)),
      faceY: parseFloat(cY.toFixed(4)),
      faceWidth: parseFloat(fW.toFixed(4)),
      faceHeight: parseFloat(fH.toFixed(4)),
      imageAspectRatio: aspect,
      boxLeft: parseFloat(minX.toFixed(4)),
      boxTop: parseFloat(minY.toFixed(4)),
      boxRight: parseFloat(maxX.toFixed(4)),
      boxBottom: parseFloat(maxY.toFixed(4)),
      geometryJson: JSON.stringify({ landmarks: landmarks, contours: contours }),
      status: isNoseAligned ? "NARIZ_ALINEADA_EN_PUNTO" : "CENTRE_SU_ROSTRO_EN_EL_PUNTO",
      timestamp: Date.now()
    };
  }

  // Inicialización de Google MediaPipe FaceMesh (468 puntos reales)
  function initFaceMesh() {
    if (faceMeshModel || isFaceMeshLoading || faceMeshFailed) return;
    if (typeof window !== 'undefined' && typeof window.FaceMesh !== 'undefined') {
      isFaceMeshLoading = true;
      try {
        console.log('[SmartRoute AI] Inicializando MediaPipe FaceMesh (468 landmarks reales)...');
        const fm = new window.FaceMesh({
          locateFile: (file) => `https://cdn.jsdelivr.net/npm/@mediapipe/face_mesh/${file}`
        });
        fm.setOptions({
          maxNumFaces: 1,
          refineLandmarks: false,
          minDetectionConfidence: 0.55,
          minTrackingConfidence: 0.55
        });
        fm.onResults(handleFaceMeshResults);
        faceMeshModel = fm;
        console.log('[SmartRoute AI] MediaPipe FaceMesh listo.');
      } catch (err) {
        console.warn('[SmartRoute AI] MediaPipe FaceMesh no disponible, usando BlazeFace:', err);
        faceMeshFailed = true;
      } finally {
        isFaceMeshLoading = false;
      }
    }
  }

  // Respaldo: carga asíncrona de BlazeFace
  async function initBlazeFace() {
    if (blazefaceModel || isModelLoading) return;
    if (typeof window !== 'undefined' && typeof blazeface !== 'undefined') {
      isModelLoading = true;
      try {
        blazefaceModel = await blazeface.load();
        console.log('[SmartRoute AI] Modelo respaldo BlazeFace cargado.');
      } catch (err) {
        console.warn('[SmartRoute AI] Error cargando BlazeFace:', err);
      } finally {
        isModelLoading = false;
      }
    }
  }

  initFaceMesh();
  initBlazeFace();
  setTimeout(initFaceMesh, 1200);
  setTimeout(initBlazeFace, 2000);

  function runFaceMeshInference(videoElement) {
    if (!faceMeshModel || isFaceMeshPredicting || faceMeshFailed) return;
    if (!videoElement || videoElement.readyState < 2 || videoElement.videoWidth === 0) return;

    isFaceMeshPredicting = true;
    lastFaceMeshVideo = videoElement;
    faceMeshModel.send({ image: videoElement }).catch(err => {
      isFaceMeshPredicting = false;
      console.warn('[SmartRoute AI] Error en MediaPipe FaceMesh, activando respaldo BlazeFace:', err);
      faceMeshFailed = true;
    });
  }

  // Respaldo geométrico para BlazeFace si MediaPipe aún no termina de cargar
  function buildBlazeFallbackGeometry(lmNorm, bL, bT, bR, bB) {
    const landmarks = {};
    const contours = {};
    const fW = Math.max(0.05, bR - bL);
    const fH = Math.max(0.05, bB - bT);
    const cX = (bL + bR) / 2.0;

    if (lmNorm && lmNorm.length >= 6) {
      const rEye = lmNorm[0];
      const lEye = lmNorm[1];
      const nose = lmNorm[2];
      // BlazeFace marca landmark[3] ligeramente alto; ajustar al centro labial real
      const mouth = [lmNorm[3][0], clamp01(lmNorm[3][1] + fH * 0.04)];
      const rEar = lmNorm[4];
      const lEar = lmNorm[5];
      const eyeMid = [(rEye[0] + lEye[0]) / 2.0, (rEye[1] + lEye[1]) / 2.0];
      const eyeDx = lEye[0] - rEye[0];
      const eyeDy = lEye[1] - rEye[1];
      const eyeDist = Math.max(0.04, Math.hypot(eyeDx, eyeDy));
      const unitX = eyeDx / eyeDist;
      const unitY = eyeDy / eyeDist;
      const perpX = -unitY;
      const perpY = unitX;

      const rCheek = [rEye[0] * 0.45 + rEar[0] * 0.35 + nose[0] * 0.20, nose[1] * 0.72 + mouth[1] * 0.28];
      const lCheek = [lEye[0] * 0.45 + lEar[0] * 0.35 + nose[0] * 0.20, nose[1] * 0.72 + mouth[1] * 0.28];
      const rMouth = [mouth[0] - eyeDx * 0.42, mouth[1] - eyeDy * 0.42];
      const lMouth = [mouth[0] + eyeDx * 0.42, mouth[1] + eyeDy * 0.42];

      landmarks.rightEye = pt(rEye[0], rEye[1]);
      landmarks.leftEye = pt(lEye[0], lEye[1]);
      landmarks.noseBase = pt(nose[0], nose[1]);
      landmarks.bottomMouth = pt(mouth[0], mouth[1] + eyeDist * 0.08);
      landmarks.rightEar = pt(rEar[0], rEar[1]);
      landmarks.leftEar = pt(lEar[0], lEar[1]);
      landmarks.rightCheek = pt(rCheek[0], rCheek[1]);
      landmarks.leftCheek = pt(lCheek[0], lCheek[1]);
      landmarks.rightMouth = pt(rMouth[0], rMouth[1]);
      landmarks.leftMouth = pt(lMouth[0], lMouth[1]);

      contours.noseBridge = [pt(eyeMid[0], eyeMid[1]), pt((eyeMid[0] + nose[0]) / 2.0, (eyeMid[1] + nose[1]) / 2.0), pt(nose[0], nose[1])];
      const foreheadY = clamp01(eyeMid[1] - eyeDist * 0.92);
      const chinY = clamp01(mouth[1] + eyeDist * 0.62);
      const ovalCenterY = (foreheadY + chinY) / 2.0;
      const radX = fW * 0.50;
      const radY = (chinY - foreheadY) / 2.0;
      const faceOval = [];
      for (let i = 0; i < 18; i++) {
        const theta = (i / 18) * Math.PI * 2.0 - Math.PI / 2.0;
        const jawTaper = Math.sin(theta) > 0 ? (1.0 - 0.16 * Math.sin(theta)) : 1.0;
        faceOval.push(pt(cX + Math.cos(theta) * radX * jawTaper, ovalCenterY + Math.sin(theta) * radY));
      }
      contours.face = faceOval;
    }
    return JSON.stringify({ landmarks: landmarks, contours: contours });
  }

  function runBlazeFaceInference(videoElement) {
    if (!blazefaceModel || isPredicting) return;
    if (!videoElement || videoElement.readyState < 2) return;

    isPredicting = true;
    blazefaceModel.estimateFaces(videoElement, false)
      .then(predictions => {
        isPredicting = false;
        const vW = videoElement.videoWidth || 640;
        const vH = videoElement.videoHeight || 480;
        const aspect = parseFloat((vW / Math.max(1, vH)).toFixed(4));

        if (!predictions || predictions.length === 0) {
          hasSmoothInit = false;
          smoothLm = null;
          lastAiResult = {
            hasFace: false,
            isNoseAligned: false,
            confidence: 0.0,
            faceX: 0.5,
            faceY: 0.5,
            faceWidth: 0.0,
            faceHeight: 0.0,
            imageAspectRatio: aspect,
            boxLeft: 0.28,
            boxTop: 0.23,
            boxRight: 0.72,
            boxBottom: 0.77,
            geometryJson: "",
            status: "SIN_ROSTRO_DETECTADO",
            timestamp: Date.now()
          };
          return;
        }

        const face = predictions[0];
        const prob = (face.probability && face.probability[0]) ? face.probability[0] : 0.98;
        const x1 = face.topLeft[0], y1 = face.topLeft[1], x2 = face.bottomRight[0], y2 = face.bottomRight[1];
        const bL = clamp01(x1 / vW), bT = clamp01(y1 / vH), bR = clamp01(x2 / vW), bB = clamp01(y2 / vH);
        const fW = Math.max(0.05, bR - bL), fH = Math.max(0.05, bB - bT);
        const cX = (bL + bR) / 2.0, cY = (bT + bB) / 2.0;

        let noseNormX = cX, noseNormY = cY;
        const rawLmNorm = [];
        if (face.landmarks && face.landmarks.length >= 3) {
          for (let i = 0; i < face.landmarks.length; i++) {
            rawLmNorm.push([clamp01(face.landmarks[i][0] / vW), clamp01(face.landmarks[i][1] / vH)]);
          }
          noseNormX = rawLmNorm[2][0];
          noseNormY = rawLmNorm[2][1];
        }

        const isNoseAligned = Math.hypot(noseNormX - 0.5, noseNormY - 0.5) <= 0.17;
        lastFaceBox = { x1: x1, y1: y1, x2: x2, y2: y2, vW: vW, vH: vH, timestamp: Date.now() };
        lastLandmarks = face.landmarks || null;

        const alpha = hasSmoothInit ? 0.45 : 1.0;
        smoothX = smoothX * (1.0 - alpha) + cX * alpha;
        smoothY = smoothY * (1.0 - alpha) + cY * alpha;
        smoothW = smoothW * (1.0 - alpha) + fW * alpha;
        smoothH = smoothH * (1.0 - alpha) + fH * alpha;
        smoothL = smoothL * (1.0 - alpha) + bL * alpha;
        smoothT = smoothT * (1.0 - alpha) + bT * alpha;
        smoothR = smoothR * (1.0 - alpha) + bR * alpha;
        smoothB = smoothB * (1.0 - alpha) + bB * alpha;

        if (rawLmNorm.length >= 6) {
          smoothLm = (!smoothLm || !hasSmoothInit)
            ? rawLmNorm
            : rawLmNorm.map((p, idx) => lerpPoint(smoothLm[idx], p, alpha));
        }
        hasSmoothInit = true;

        lastAiResult = {
          hasFace: true,
          isNoseAligned: isNoseAligned,
          confidence: parseFloat(prob.toFixed(3)),
          faceX: parseFloat(smoothX.toFixed(3)),
          faceY: parseFloat(smoothY.toFixed(3)),
          faceWidth: parseFloat(smoothW.toFixed(3)),
          faceHeight: parseFloat(smoothH.toFixed(3)),
          imageAspectRatio: aspect,
          boxLeft: parseFloat(smoothL.toFixed(4)),
          boxTop: parseFloat(smoothT.toFixed(4)),
          boxRight: parseFloat(smoothR.toFixed(4)),
          boxBottom: parseFloat(smoothB.toFixed(4)),
          geometryJson: buildBlazeFallbackGeometry(smoothLm, smoothL, smoothT, smoothR, smoothB),
          status: isNoseAligned ? "NARIZ_ALINEADA_EN_PUNTO" : "CENTRE_SU_ROSTRO_EN_EL_PUNTO",
          timestamp: Date.now()
        };
      })
      .catch(err => {
        isPredicting = false;
        console.warn('[SmartRoute AI] Error en BlazeFace:', err);
      });
  }

  // Función invocada por Flutter cada ~120ms
  window.__smartroute_analyze_face = function (videoElement) {
    if (!videoElement) {
      return { hasFace: false, isNoseAligned: false, confidence: 0.0, faceX: 0.5, faceY: 0.5, faceWidth: 0.0, faceHeight: 0.0, status: "SIN_VIDEO" };
    }
    if (videoElement.readyState < 2 || videoElement.videoWidth === 0 || videoElement.videoHeight === 0) {
      return { hasFace: false, isNoseAligned: false, confidence: 0.0, faceX: 0.5, faceY: 0.5, faceWidth: 0.0, faceHeight: 0.0, status: "CONECTANDO_CAMARA" };
    }

    if (!faceMeshModel && !faceMeshFailed) {
      initFaceMesh();
    }

    if (faceMeshModel && !faceMeshFailed) {
      runFaceMeshInference(videoElement);
      if (Date.now() - lastAiResult.timestamp < 900) {
        return lastAiResult;
      }
    }

    // Respaldo con BlazeFace mientras MediaPipe descarga WASM o si no está disponible
    if (blazefaceModel) {
      runBlazeFaceInference(videoElement);
      if (Date.now() - lastAiResult.timestamp < 900) {
        return lastAiResult;
      }
    } else {
      initBlazeFace();
    }

    return {
      hasFace: false,
      isNoseAligned: false,
      confidence: 0.0,
      faceX: 0.5,
      faceY: 0.5,
      faceWidth: 0.0,
      faceHeight: 0.0,
      status: "CALIBRANDO_RED_NEURONAL"
    };
  };

  // Extrae recorte 16x16 en escala de grises + proporciones anatómicas reales
  window.__smartroute_capture_face_sample = function (videoElement) {
    if (!videoElement || videoElement.readyState < 2 || videoElement.videoWidth === 0 || videoElement.videoHeight === 0) {
      return null;
    }

    const vW = videoElement.videoWidth;
    const vH = videoElement.videoHeight;
    const gridSize = 16;

    if (!sampleCanvas) {
      sampleCanvas = document.createElement('canvas');
      sampleCanvas.width = gridSize;
      sampleCanvas.height = gridSize;
    }

    const ctx = sampleCanvas.getContext('2d', { willReadFrequently: true });
    if (!ctx) return null;

    const freshFace = lastFaceBox && (Date.now() - lastFaceBox.timestamp < 1500);
    let sx, sy, sw, sh;
    if (freshFace) {
      sx = Math.max(0, lastFaceBox.x1);
      sy = Math.max(0, lastFaceBox.y1);
      sw = Math.max(16, Math.min(vW - sx, lastFaceBox.x2 - lastFaceBox.x1));
      sh = Math.max(16, Math.min(vH - sy, lastFaceBox.y2 - lastFaceBox.y1));
    } else {
      sw = Math.floor(vW * 0.44);
      sh = Math.floor(vH * 0.58);
      sx = Math.floor((vW - sw) / 2);
      sy = Math.floor((vH - sh) / 2);
    }

    ctx.clearRect(0, 0, gridSize, gridSize);
    ctx.drawImage(videoElement, sx, sy, sw, sh, 0, 0, gridSize, gridSize);
    const imgData = ctx.getImageData(0, 0, gridSize, gridSize).data;

    const luminance = [];
    for (let i = 0; i < imgData.length; i += 4) {
      const gray = (0.299 * imgData[i]) + (0.587 * imgData[i + 1]) + (0.114 * imgData[i + 2]);
      luminance.push(Number(gray.toFixed(2)));
    }

    let eyeDistanceRatio = 0.36;
    let eyeToNoseRatio = 0.28;
    let noseToMouthRatio = 0.24;
    if (freshFace && lastLandmarks && lastLandmarks.length >= 4 && sw > 0 && sh > 0) {
      const rEye = lastLandmarks[0];
      const lEye = lastLandmarks[1];
      const nose = lastLandmarks[2];
      const mouth = lastLandmarks[3];
      const eyeDist = Math.hypot(lEye[0] - rEye[0], lEye[1] - rEye[1]);
      const eyeMidY = (rEye[1] + lEye[1]) / 2.0;
      eyeDistanceRatio = Math.min(0.85, Math.max(0.10, eyeDist / sw));
      eyeToNoseRatio = Math.min(0.75, Math.max(0.05, Math.abs(nose[1] - eyeMidY) / sh));
      noseToMouthRatio = Math.min(0.75, Math.max(0.05, Math.abs(mouth[1] - nose[1]) / sh));
    }

    return JSON.stringify({
      gridWidth: gridSize,
      gridHeight: gridSize,
      luminance: luminance,
      hasFace: freshFace ? true : lastAiResult.hasFace,
      confidence: freshFace ? lastAiResult.confidence : 0.78,
      aspectRatio: Number((sw / Math.max(1, sh)).toFixed(4)),
      eyeDistanceRatio: Number(eyeDistanceRatio.toFixed(4)),
      eyeToNoseRatio: Number(eyeToNoseRatio.toFixed(4)),
      noseToMouthRatio: Number(noseToMouthRatio.toFixed(4)),
      source: freshFace ? 'mediapipe_facemesh_canvas' : 'web_canvas_center'
    });
  };
})();

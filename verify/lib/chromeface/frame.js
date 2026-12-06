// The page around this frame reads what the frame sees, since the frame is another origin.
parent.postMessage({ hushFrame: navigator.userAgent }, "*");

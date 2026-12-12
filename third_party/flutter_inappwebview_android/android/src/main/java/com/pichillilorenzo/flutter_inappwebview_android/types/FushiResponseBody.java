package com.pichillilorenzo.flutter_inappwebview_android.types;

import android.content.Context;
import android.os.Build;
import android.util.Log;
import android.webkit.WebResourceResponse;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;

import java.io.ByteArrayInputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.util.Map;

/**
 * Fushi patch (BUG-5671): builds the {@link WebResourceResponse} for a
 * {@code shouldInterceptRequest} reply, optionally streaming the body from a file.
 *
 * <p>The Dart reply of {@code shouldInterceptRequest} is a platform-channel result that
 * {@code StandardMessageCodec} decodes on the main thread into a Java {@code byte[]}. Manga
 * pages, EPUB images and chapter HTML are 1-14 MB, so a few of them in flight exhausted the
 * 256 MB Java heap ({@code OutOfMemoryError} in {@code StandardMessageCodec.readBytes}). The
 * app therefore sends large bodies as a file path in the {@code fushiBodyFile} key (see
 * {@code fushi/lib/src/webview/webview_resource_response.dart}); the file is opened here, on
 * the WebView IO thread, and streamed by the WebView without ever being held in the Java heap.
 *
 * <p>{@code fushiBodyFileDelete} marks a one-shot spill file: it is unlinked right after it is
 * opened (the open descriptor keeps the data readable). Deletion is only honoured inside the
 * spill directory under the app cache dir, so a wrong flag can never delete user files.
 */
public final class FushiResponseBody {
  private static final String LOG_TAG = "FushiResponseBody";

  /** Must match {@code AppStorageArea.webViewResponseBodyTemp} on the Dart side. */
  public static final String SPILL_DIR_NAME = "fushi_webview_body";

  private FushiResponseBody() {}

  @NonNull
  public static WebResourceResponse toWebResourceResponse(@NonNull Context context,
                                                          @NonNull WebResourceResponseExt response) {
    String contentType = response.getContentType();
    String contentEncoding = response.getContentEncoding();
    Map<String, String> responseHeaders = response.getHeaders();
    Integer statusCode = response.getStatusCode();
    String reasonPhrase = response.getReasonPhrase();

    InputStream inputStream;
    String bodyFile = response.getBodyFile();
    if (bodyFile != null) {
      inputStream = openBodyFile(context, bodyFile, response.isDeleteBodyFile());
      if (inputStream == null) {
        statusCode = 404;
        reasonPhrase = "Not Found";
        inputStream = new ByteArrayInputStream(new byte[0]);
      }
    } else {
      byte[] data = response.getData();
      inputStream = (data != null) ? new ByteArrayInputStream(data) : null;
    }

    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP && statusCode != null && reasonPhrase != null) {
      return new WebResourceResponse(contentType, contentEncoding, statusCode, reasonPhrase, responseHeaders, inputStream);
    } else {
      return new WebResourceResponse(contentType, contentEncoding, inputStream);
    }
  }

  @Nullable
  private static InputStream openBodyFile(@NonNull Context context, @NonNull String path, boolean deleteAfterOpen) {
    File file = new File(path);
    FileInputStream stream;
    try {
      stream = new FileInputStream(file);
    } catch (IOException | SecurityException e) {
      Log.e(LOG_TAG, "cannot open response body file " + path, e);
      return null;
    }
    if (deleteAfterOpen && isSpillFile(context, file) && !file.delete()) {
      Log.w(LOG_TAG, "cannot delete response body file " + path);
    }
    return stream;
  }

  private static boolean isSpillFile(@NonNull Context context, @NonNull File file) {
    try {
      File spillDir = new File(context.getCacheDir(), SPILL_DIR_NAME).getCanonicalFile();
      File parent = file.getCanonicalFile().getParentFile();
      return parent != null && parent.equals(spillDir);
    } catch (IOException | SecurityException e) {
      Log.w(LOG_TAG, "cannot resolve response body file " + file, e);
      return false;
    }
  }
}

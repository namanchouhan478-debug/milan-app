package com.milan.dating;

import android.app.Activity;
import android.content.Intent;
import android.graphics.Insets;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.CancellationSignal;
import android.os.Handler;
import android.os.Looper;
import android.view.View;
import android.view.Window;
import android.view.WindowInsets;
import android.view.WindowInsetsController;
import android.webkit.JavascriptInterface;
import android.window.OnBackInvokedCallback;
import android.window.OnBackInvokedDispatcher;
import android.webkit.ValueCallback;
import android.webkit.WebChromeClient;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.FrameLayout;

import androidx.annotation.NonNull;
import androidx.credentials.Credential;
import androidx.credentials.CredentialManager;
import androidx.credentials.CredentialManagerCallback;
import androidx.credentials.CustomCredential;
import androidx.credentials.GetCredentialRequest;
import androidx.credentials.GetCredentialResponse;
import androidx.credentials.exceptions.GetCredentialCancellationException;
import androidx.credentials.exceptions.GetCredentialException;
import androidx.credentials.exceptions.NoCredentialException;

import com.android.billingclient.api.BillingClient;
import com.android.billingclient.api.BillingClientStateListener;
import com.android.billingclient.api.BillingFlowParams;
import com.android.billingclient.api.BillingResult;
import com.android.billingclient.api.PendingPurchasesParams;
import com.android.billingclient.api.ProductDetails;
import com.android.billingclient.api.Purchase;
import com.android.billingclient.api.QueryProductDetailsParams;
import com.android.billingclient.api.QueryPurchasesParams;
import com.google.android.libraries.identity.googleid.GetSignInWithGoogleOption;
import com.google.android.libraries.identity.googleid.GoogleIdTokenCredential;

import org.json.JSONArray;
import org.json.JSONObject;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.Collections;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.Executor;

public class MainActivity extends Activity {

    private static final int PICK_PHOTO = 101;
    private WebView webView;
    private FrameLayout rootView;
    private ValueCallback<Uri[]> photoCallback;
    private final Handler main = new Handler(Looper.getMainLooper());
    private final Executor mainExecutor = main::post;

    private BillingClient billing;
    private final Map<String, ProductDetails> products = new HashMap<>();

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        webView = new WebView(this);
        FrameLayout root = new FrameLayout(this);
        rootView = root;
        applyBars(true);   // Crushy ka default look dark hai; app khulte hi JS sahi theme bata deta hai
        root.addView(webView, new FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT));
        setContentView(root);

        // Android 13+ (aur Android 16 pe zaroori): naya back-button tarika
        if (Build.VERSION.SDK_INT >= 33) {
            OnBackInvokedCallback backCb = this::handleBack;
            getOnBackInvokedDispatcher().registerOnBackInvokedCallback(OnBackInvokedDispatcher.PRIORITY_DEFAULT, backCb);
        }

        // Android 15+ mein app poori screen (status bar + navigation bar ke neeche) tak jaata hai.
        // Isliye bahar wale layout ko padding dete hain, taaki app upar-neeche ki patti aur keyboard se bache.
        if (Build.VERSION.SDK_INT >= 35) {
            root.setOnApplyWindowInsetsListener((v, insets) -> {
                Insets bars = insets.getInsets(WindowInsets.Type.systemBars() | WindowInsets.Type.displayCutout());
                Insets ime = insets.getInsets(WindowInsets.Type.ime());
                v.setPadding(bars.left, bars.top, bars.right, Math.max(bars.bottom, ime.bottom));
                return WindowInsets.CONSUMED;
            });
            root.requestApplyInsets();
        }

        WebSettings s = webView.getSettings();
        s.setJavaScriptEnabled(true);
        s.setDomStorageEnabled(true);
        s.setAllowFileAccess(true);
        s.setMediaPlaybackRequiresUserGesture(false);

        webView.addJavascriptInterface(new Bridge(), "MilanNative");
        webView.setWebViewClient(new WebViewClient() {
            @Override
            public boolean shouldOverrideUrlLoading(WebView view, String url) {
                // Bahar ke links (privacy policy, Play subscriptions) browser mein khulein
                if (url.startsWith("http")) {
                    try { startActivity(new Intent(Intent.ACTION_VIEW, Uri.parse(url))); } catch (Exception ignored) { }
                    return true;
                }
                // upi://, tel:, mailto: jaise links: sahi app me kholo (WebView inhe khud nahi khol sakta)
                if (!url.startsWith("file:") && !url.startsWith("about:") && !url.startsWith("javascript:") && !url.startsWith("data:") && !url.startsWith("blob:")) {
                    try { startActivity(new Intent(Intent.ACTION_VIEW, Uri.parse(url))); } catch (Exception ignored) { }
                    return true;
                }
                return false;
            }
        });
        webView.setWebChromeClient(new WebChromeClient() {
            @Override
            public boolean onShowFileChooser(WebView view, ValueCallback<Uri[]> callback,
                                             FileChooserParams params) {
                if (photoCallback != null) photoCallback.onReceiveValue(null);
                photoCallback = callback;
                Intent i = new Intent(Intent.ACTION_GET_CONTENT);
                i.addCategory(Intent.CATEGORY_OPENABLE);
                i.setType("image/*");
                try {
                    startActivityForResult(Intent.createChooser(i, "Choose a photo"), PICK_PHOTO);
                } catch (Exception e) {
                    photoCallback = null;
                    return false;
                }
                return true;
            }
        });

        setupBilling();
        webView.loadUrl("file:///android_asset/index.html");
    }

    /* ------------------------------------------------------------------ */
    /*  JavaScript ko jawab bhejna                                         */
    /* ------------------------------------------------------------------ */
    private void callJs(String fn, JSONObject data) {
        final String js = "window.milanNative&&window.milanNative." + fn + "(" + JSONObject.quote(data.toString()) + ")";
        main.post(() -> webView.evaluateJavascript(js, null));
    }

    private static JSONObject obj(Object... kv) {
        JSONObject o = new JSONObject();
        try { for (int i = 0; i + 1 < kv.length; i += 2) o.put((String) kv[i], kv[i + 1]); } catch (Exception ignored) { }
        return o;
    }

    private static String sha256Hex(String s) {
        try {
            byte[] d = MessageDigest.getInstance("SHA-256").digest(s.getBytes(StandardCharsets.UTF_8));
            StringBuilder b = new StringBuilder();
            for (byte x : d) b.append(String.format("%02x", x));
            return b.toString();
        } catch (Exception e) { return s; }
    }

    /* ------------------------------------------------------------------ */
    /*  Google se login                                                    */
    /* ------------------------------------------------------------------ */
    private void googleSignIn(String webClientId, String rawNonce) {
        try {
            GetSignInWithGoogleOption option = new GetSignInWithGoogleOption.Builder(webClientId)
                    .setNonce(sha256Hex(rawNonce))   // Google ko hashed nonce, Supabase ko raw nonce
                    .build();
            GetCredentialRequest request = new GetCredentialRequest.Builder()
                    .addCredentialOption(option)
                    .build();
            CredentialManager cm = CredentialManager.create(this);
            cm.getCredentialAsync(this, request, new CancellationSignal(), mainExecutor,
                    new CredentialManagerCallback<GetCredentialResponse, GetCredentialException>() {
                        @Override
                        public void onResult(GetCredentialResponse response) {
                            Credential c = response.getCredential();
                            if (c instanceof CustomCredential
                                    && GoogleIdTokenCredential.TYPE_GOOGLE_ID_TOKEN_CREDENTIAL.equals(c.getType())) {
                                try {
                                    GoogleIdTokenCredential g = GoogleIdTokenCredential.createFrom(c.getData());
                                    callJs("onGoogle", obj("idToken", g.getIdToken(),
                                            "name", g.getDisplayName() == null ? "" : g.getDisplayName()));
                                } catch (Exception e) {
                                    callJs("onGoogle", obj("error", "bad_token", "message", String.valueOf(e.getMessage())));
                                }
                            } else {
                                callJs("onGoogle", obj("error", "bad_credential"));
                            }
                        }

                        @Override
                        public void onError(@NonNull GetCredentialException e) {
                            String code = (e instanceof GetCredentialCancellationException) ? "cancelled"
                                    : (e instanceof NoCredentialException) ? "no_account" : "failed";
                            callJs("onGoogle", obj("error", code, "message", String.valueOf(e.getMessage())));
                        }
                    });
        } catch (Exception e) {
            callJs("onGoogle", obj("error", "failed", "message", String.valueOf(e.getMessage())));
        }
    }

    /* ------------------------------------------------------------------ */
    /*  Google Play Billing                                                */
    /* ------------------------------------------------------------------ */
    private void setupBilling() {
        billing = BillingClient.newBuilder(this)
                .setListener(this::onPurchasesUpdated)
                .enablePendingPurchases(PendingPurchasesParams.newBuilder().enableOneTimeProducts().build())
                .build();
        connectBilling(null);
    }

    private void connectBilling(Runnable then) {
        if (billing.isReady()) { if (then != null) then.run(); return; }
        billing.startConnection(new BillingClientStateListener() {
            @Override
            public void onBillingSetupFinished(@NonNull BillingResult r) {
                if (then != null) main.post(then);
            }

            @Override
            public void onBillingServiceDisconnected() { }
        });
    }

    private JSONArray purchasesJson(List<Purchase> list) {
        JSONArray a = new JSONArray();
        if (list == null) return a;
        for (Purchase p : list) {
            String state = p.getPurchaseState() == Purchase.PurchaseState.PURCHASED ? "PURCHASED"
                    : p.getPurchaseState() == Purchase.PurchaseState.PENDING ? "PENDING" : "UNKNOWN";
            for (String pid : p.getProducts()) {
                a.put(obj("productId", pid, "token", p.getPurchaseToken(), "state", state,
                        "orderId", p.getOrderId() == null ? "" : p.getOrderId(), "acknowledged", p.isAcknowledged()));
            }
        }
        return a;
    }

    private void queryProducts(String idsCsv) {
        connectBilling(() -> {
            if (!billing.isReady()) { callJs("onProducts", obj("error", "unavailable")); return; }
            List<QueryProductDetailsParams.Product> list = new ArrayList<>();
            for (String id : idsCsv.split(",")) {
                if (id.trim().isEmpty()) continue;
                list.add(QueryProductDetailsParams.Product.newBuilder()
                        .setProductId(id.trim()).setProductType(BillingClient.ProductType.SUBS).build());
            }
            billing.queryProductDetailsAsync(QueryProductDetailsParams.newBuilder().setProductList(list).build(),
                    (result, details) -> {
                        JSONArray out = new JSONArray();
                        if (details != null) for (ProductDetails d : details) {
                            products.put(d.getProductId(), d);
                            String price = "";
                            List<ProductDetails.SubscriptionOfferDetails> offers = d.getSubscriptionOfferDetails();
                            if (offers != null && !offers.isEmpty()) {
                                List<ProductDetails.PricingPhase> phases = offers.get(0).getPricingPhases().getPricingPhaseList();
                                if (!phases.isEmpty()) price = phases.get(phases.size() - 1).getFormattedPrice();
                            }
                            out.put(obj("productId", d.getProductId(), "title", d.getName(), "price", price));
                        }
                        callJs("onProducts", obj("code", result.getResponseCode(), "products", out));
                    });
        });
    }

    private void buy(String productId, String accountId) {
        connectBilling(() -> {
            ProductDetails d = products.get(productId);
            if (!billing.isReady() || d == null) {
                callJs("onPurchase", obj("error", billing.isReady() ? "product_not_found" : "unavailable"));
                return;
            }
            List<ProductDetails.SubscriptionOfferDetails> offers = d.getSubscriptionOfferDetails();
            if (offers == null || offers.isEmpty()) { callJs("onPurchase", obj("error", "no_offer")); return; }
            BillingFlowParams.ProductDetailsParams pdp = BillingFlowParams.ProductDetailsParams.newBuilder()
                    .setProductDetails(d)
                    .setOfferToken(offers.get(0).getOfferToken())
                    .build();
            BillingFlowParams params = BillingFlowParams.newBuilder()
                    .setProductDetailsParamsList(Collections.singletonList(pdp))
                    .setObfuscatedAccountId(accountId)   // Supabase user id: server isi se check karta hai
                    .build();
            BillingResult r = billing.launchBillingFlow(this, params);
            if (r.getResponseCode() != BillingClient.BillingResponseCode.OK) {
                callJs("onPurchase", obj("error", "launch_failed", "code", r.getResponseCode()));
            }
        });
    }

    private void onPurchasesUpdated(@NonNull BillingResult r, List<Purchase> purchases) {
        int code = r.getResponseCode();
        if (code == BillingClient.BillingResponseCode.OK) {
            callJs("onPurchase", obj("code", code, "purchases", purchasesJson(purchases)));
        } else if (code == BillingClient.BillingResponseCode.USER_CANCELED) {
            callJs("onPurchase", obj("error", "cancelled"));
        } else if (code == BillingClient.BillingResponseCode.ITEM_ALREADY_OWNED) {
            callJs("onPurchase", obj("error", "already_owned"));
        } else {
            callJs("onPurchase", obj("error", "failed", "code", code));
        }
    }

    private void restore() {
        connectBilling(() -> {
            if (!billing.isReady()) { callJs("onRestore", obj("error", "unavailable")); return; }
            billing.queryPurchasesAsync(QueryPurchasesParams.newBuilder()
                            .setProductType(BillingClient.ProductType.SUBS).build(),
                    (result, list) -> callJs("onRestore", obj("code", result.getResponseCode(), "purchases", purchasesJson(list))));
        });
    }

    /* ------------------------------------------------------------------ */
    /*  JavaScript se aane wale calls (window.MilanNative)                 */
    /* ------------------------------------------------------------------ */
    private class Bridge {
        @JavascriptInterface
        public boolean has(String feature) {
            return "google".equals(feature) || "billing".equals(feature) || "theme".equals(feature);
        }

        // Dark / Light: upar-neeche ki patti (status bar, navigation bar) ka rang app se milao
        @JavascriptInterface
        public void setTheme(String mode) {
            main.post(() -> applyBars(!"light".equals(mode)));
        }

        @JavascriptInterface
        public void googleSignIn(String webClientId, String rawNonce) {
            main.post(() -> MainActivity.this.googleSignIn(webClientId, rawNonce));
        }

        @JavascriptInterface
        public void billingProducts(String idsCsv) {
            main.post(() -> queryProducts(idsCsv));
        }

        @JavascriptInterface
        public void billingBuy(String productId, String accountId) {
            main.post(() -> buy(productId, accountId));
        }

        @JavascriptInterface
        public void billingRestore() {
            main.post(MainActivity.this::restore);
        }

        // UPI app kholo (Google Pay, PhonePe, Paytm...). Koi UPI app na ho to false.
        @JavascriptInterface
        public boolean openUpi(String url) {
            if (url == null || !url.startsWith("upi://pay")) return false;
            try {
                startActivity(new Intent(Intent.ACTION_VIEW, Uri.parse(url)));
                return true;
            } catch (Exception e) {
                return false;
            }
        }

        @JavascriptInterface
        public void openUrl(String url) {
            main.post(() -> {
                try { startActivity(new Intent(Intent.ACTION_VIEW, Uri.parse(url))); } catch (Exception ignored) { }
            });
        }
    }

    @Override
    protected void onActivityResult(int requestCode, int resultCode, Intent data) {
        super.onActivityResult(requestCode, resultCode, data);
        if (requestCode == PICK_PHOTO && photoCallback != null) {
            Uri[] result = null;
            if (resultCode == RESULT_OK && data != null && data.getData() != null) {
                result = new Uri[]{data.getData()};
            }
            photoCallback.onReceiveValue(result);
            photoCallback = null;
        }
    }

    @SuppressWarnings("deprecation")
    private void applyBars(boolean dark) {
        int bg = dark ? 0xFF0F0319 : 0xFFF7F2F5;
        if (rootView != null) rootView.setBackgroundColor(bg);
        if (webView != null) webView.setBackgroundColor(bg);
        Window w = getWindow();
        w.getDecorView().setBackgroundColor(bg);
        if (Build.VERSION.SDK_INT < 35) {
            w.setStatusBarColor(bg);
            w.setNavigationBarColor(bg);
        }
        if (Build.VERSION.SDK_INT >= 30) {
            WindowInsetsController c = w.getInsetsController();
            if (c != null) {
                int mask = WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS
                        | WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS;
                c.setSystemBarsAppearance(dark ? 0 : mask, mask);
            }
        } else {
            View d = w.getDecorView();
            int light = View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR | View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR;
            int f = d.getSystemUiVisibility();
            d.setSystemUiVisibility(dark ? (f & ~light) : (f | light));
        }
    }

    @Override
    protected void onDestroy() {
        if (billing != null) billing.endConnection();
        super.onDestroy();
    }

    // Back button: pehle app ke andar ki screen band ho, phir app se bahar
    private void handleBack() {
        webView.evaluateJavascript("(window.appBack && window.appBack()) ? 1 : 0", value -> {
            if (!"1".equals(value)) moveTaskToBack(true);
        });
    }

    // Purane Android (12 ya neeche) ke liye
    @Override
    @SuppressWarnings("deprecation")
    public void onBackPressed() {
        if (Build.VERSION.SDK_INT >= 33) { handleBack(); return; }
        webView.evaluateJavascript("(window.appBack && window.appBack()) ? 1 : 0", value -> {
            if (!"1".equals(value)) MainActivity.super.onBackPressed();
        });
    }
}

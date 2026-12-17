<?php
/**
 * Plugin Name: Lab PostHog (tracking + heatmap data)
 * Description: Loads posthog-js, enables PostHog's native heatmaps, and sends two custom events
 *              with coordinates that end up in Supabase (see supabase/migrations/001_init.sql):
 *                lab_click            page x/y, document size, viewport, CSS selector
 *                lab_scroll_milestone 25 / 50 / 75 / 100 % depth reached
 *
 * Env (set in docker-compose): POSTHOG_PROJECT_API_KEY, POSTHOG_INGEST_HOST, POSTHOG_ENABLE_HEATMAPS
 */
if (!defined('ABSPATH')) {
    exit;
}

function lab_posthog_head() {
    $key = getenv('POSTHOG_PROJECT_API_KEY');
    if (!$key) {
        return;                                   // not configured -> no tracking
    }
    if (is_user_logged_in() && current_user_can('manage_options')) {
        return;                                   // do not track the admin
    }
    $cfg = [
        'key'  => $key,
        'host' => rtrim(getenv('POSTHOG_INGEST_HOST') ?: 'https://us.i.posthog.com', '/'),
        'heat' => getenv('POSTHOG_ENABLE_HEATMAPS') !== 'false',
    ];
    ?>
<script>
window.__LAB_PH = <?php echo wp_json_encode($cfg, JSON_HEX_TAG | JSON_HEX_AMP); ?>;
!function(t,e){var o,n,p,r;e.__SV||(window.posthog=e,e._i=[],e.init=function(i,s,a){function g(t,e){var o=e.split(".");2==o.length&&(t=t[o[0]],e=o[1]),t[e]=function(){t.push([e].concat(Array.prototype.slice.call(arguments,0)))}}(p=t.createElement("script")).type="text/javascript",p.crossOrigin="anonymous",p.async=!0,p.src=s.api_host.replace(".i.posthog.com","-assets.i.posthog.com")+"/static/array.js",(r=t.getElementsByTagName("script")[0]).parentNode.insertBefore(p,r);var u=e;for(void 0!==a?u=e[a]=[]:a="posthog",u.people=u.people||[],u.toString=function(t){var e="posthog";return"posthog"!==a&&(e+="."+a),t||(e+=" (stub)"),e},u.people.toString=function(){return u.toString(1)+".people (stub)"},o="init capture register register_once register_for_session unregister unregister_for_session getFeatureFlag getFeatureFlagPayload isFeatureEnabled reloadFeatureFlags updateEarlyAccessFeatureEnrollment getEarlyAccessFeatures on onFeatureFlags onSessionId getSurveys getActiveMatchingSurveys renderSurvey canRenderSurvey getNextSurveyStep identify setPersonProperties group resetGroups setPersonPropertiesForFlags resetGroupPropertiesForFlags reset get_distinct_id getGroups get_session_id get_session_replay_url alias set_config startSessionRecording stopSessionRecording sessionRecordingStarted captureException loadToolbar get_property getSessionProperty createPersonProfile opt_in_capturing opt_out_capturing has_opted_in_capturing has_opted_out_capturing clear_opt_in_out_capturing debug".split(" "),n=0;n<o.length;n++)g(u,o[n]);e._i.push([i,s,a])},e.__SV=1)}(document,window.posthog||[]);

posthog.init(window.__LAB_PH.key, {
  api_host: window.__LAB_PH.host,
  capture_pageview: true,
  capture_pageleave: true,            // required by PostHog's scrollmap
  autocapture: true,                  // required by PostHog's clickmap
  enable_heatmaps: window.__LAB_PH.heat,
  disable_session_recording: true
});
posthog.register({ lab_site: 'wordpress-lab' });

/* ---- Heatmap data for Supabase: events that carry coordinates / depth ---- */
(function () {
  var MAX_CLICKS = 40, clicks = 0, depthSent = { 25: false, 50: false, 75: false, 100: false }, ticking = false;

  function send(name, props) { try { posthog.capture(name, props); } catch (e) {} }

  function docSize() {
    var d = document.documentElement, b = document.body || {};
    return {
      w: Math.max(d.scrollWidth, b.scrollWidth || 0, d.clientWidth),
      h: Math.max(d.scrollHeight, b.scrollHeight || 0, d.clientHeight)
    };
  }

  // short, stable selector: tag#id or tag.class1.class2, up to 4 levels (never includes values)
  function selector(el) {
    var parts = [], n = 0;
    while (el && el.nodeType === 1 && n < 4) {
      var s = el.tagName.toLowerCase();
      if (el.id) { parts.unshift(s + '#' + el.id); break; }
      if (el.classList && el.classList.length) {
        s += '.' + Array.prototype.slice.call(el.classList, 0, 2).join('.');
      }
      parts.unshift(s);
      el = el.parentElement; n++;
    }
    return parts.join('>');
  }

  document.addEventListener('click', function (e) {
    if (clicks >= MAX_CLICKS) { return; }
    clicks++;
    var t = e.target, sz = docSize(), tag = t && t.tagName ? t.tagName : '';
    // never send what the visitor typed: no text for form controls
    var text = (['INPUT', 'TEXTAREA', 'SELECT', 'OPTION'].indexOf(tag) > -1) ? '' : String(t.innerText || '').trim().slice(0, 50);
    send('lab_click', {
      lab_x: Math.round(e.pageX), lab_y: Math.round(e.pageY),
      lab_doc_w: sz.w, lab_doc_h: sz.h,
      lab_vw: window.innerWidth, lab_vh: window.innerHeight,
      lab_selector: selector(t), lab_text: text
    });
  }, true);

  function checkDepth() {
    ticking = false;
    var sz = docSize();
    var pct = Math.min(100, ((window.pageYOffset + window.innerHeight) / sz.h) * 100);
    [25, 50, 75, 100].forEach(function (th) {
      if (!depthSent[th] && pct >= th - 0.5) {
        depthSent[th] = true;
        send('lab_scroll_milestone', { lab_depth_pct: th, lab_doc_h: sz.h, lab_vh: window.innerHeight, lab_vw: window.innerWidth });
      }
    });
  }
  window.addEventListener('scroll', function () {
    if (!ticking) { ticking = true; window.requestAnimationFrame(checkDepth); }
  }, { passive: true });
  window.addEventListener('load', checkDepth);   // short pages: whole page already visible
})();
</script>
    <?php
}
add_action('wp_head', 'lab_posthog_head', 1);
add_action('login_head', 'lab_posthog_head', 1);

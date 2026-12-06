import Foundation

// Arc's Supercopy: the page's URL without the query items that only track where a click came from.
// The names follow Firefox's Copy Clean Link list, less "var", which too many sites use for real content.
public enum CleanLink {
    static let prefixes = ["utm_"]

    static let global: Set<String> = [
        "__hsfp", "__hssc", "__hstc", "_branch_match_id", "_bta_c", "_bta_tid", "_ga", "_gl", "_hsenc", "_hsmi", "_ke",
        "_kx", "adgroupid", "adid", "adtype", "bg_aid_k", "bg_aid_v", "bg_campaign", "bg_kw", "bg_source",
        "bg_source_id", "channable", "cq_cmp", "cq_con", "cq_med", "cq_net", "cq_plac", "cq_plt", "cq_src", "cq_term",
        "cto_pld", "dm_i", "ef_id", "epik", "fbadid", "fbc_id", "fbclid", "gad_campaignid", "gad_source", "gadid",
        "gbraid", "gclid", "gclsrc", "gpromocode", "gqt", "h_ad_id", "hsa_acc", "hsa_ad", "hsa_cam", "hsa_grp",
        "hsa_kw", "hsa_la", "hsa_mt", "hsa_net", "hsa_ol", "hsa_src", "hsa_tgt", "hsa_ver", "hsctatracking", "im_ref",
        "klar_adid", "klar_cpid", "klar_source", "li_fat_id", "matomo_campaign", "matomo_cid", "matomo_content",
        "matomo_group", "matomo_keyword", "matomo_medium", "matomo_placement", "matomo_source", "mc_cid", "mc_eid",
        "meta_placement", "meta_site_source", "mkwid", "msclkid", "mtm_campaign", "mtm_cid", "mtm_content",
        "mtm_group", "mtm_keyword", "mtm_medium", "mtm_placement", "mtm_source", "nb_adtype", "nb_ap", "nb_expid_meta",
        "nb_fii", "nb_klid", "nb_kwd", "nb_li_ms", "nb_lp_ms", "nb_mi", "nb_mt", "nb_pc", "nb_pi", "nb_placement",
        "nb_ppi", "nb_ti", "nbt", "ndclid", "padid", "pcrid", "piwik_campaign", "piwik_keyword", "piwik_kwd",
        "pk_campaign", "pk_cid", "pk_content", "pk_keyword", "pk_kwd", "pk_medium", "pk_source", "pl_gc",
        "redirect_log_mongo_id", "redirect_mongo_id", "rtbhc", "rtid", "s_cid", "s_kwcid", "sb_referer_host", "scadid",
        "sccid", "srsltid", "trk_contact", "trk_module", "trk_msg", "trk_sid", "ttadid", "ttclid", "tw_adid",
        "tw_campaign", "tw_content", "tw_kwdid", "tw_source", "tw_term", "twclid", "vero_conv", "wbraid",
        "wt_mc", "yclid", "ymid",
    ]

    // A site's rule reaches its subdomains too, so www. and m. hosts share it.
    static let sites: [(sites: [String], names: Set<String>, prefixes: [String])] = [
        (["youtube.com", "youtu.be"], ["si", "feature", "pp", "kw", "is"], []),
        (["x.com", "twitter.com"], ["s", "t", "ref_src", "ref_url", "refsrc", "cxt"], []),
        (["instagram.com"], ["igshid", "igsh", "ig_rid"], []),
        (["spotify.com"], ["si"], []),
        (["amazon.com", "amazon.co.uk", "amazon.ca", "amazon.de", "amazon.fr", "amazon.co.jp", "amazon.in", "audible.com"],
         ["ref", "ref_", "psc", "sr", "sprefix", "s_prefix", "crid", "dib", "dib_tag", "content-id", "social_share", "ascsubtag",
          "creative", "creativeasin", "sbo", "sp_csd", "store_ref", "plink"],
         ["pd_rd_", "pf_rd_"]),
        (["linkedin.com"], ["trk", "trackingid", "refid", "lipi", "rcm", "origin", "alternatechannel", "ebp"], []),
        (["reddit.com"], ["share_id", "ref", "ref_source", "ref_campaign", "correlation_id"], []),
        (["tiktok.com"], ["is_from_webapp", "sender_device", "share_app_id", "share_author_id", "tt_from", "web_id", "_r", "_t"], []),
        (["google.com"], ["ved", "ei", "sca_esv", "sxsrf", "rlz", "sourceid", "aqs", "usg", "gs_lcrp", "gs_lp", "uact", "sclient"], []),
        (["github.com"], ["email_token", "email_source"], []),
        (["nytimes.com"], ["smid"], []),
        (["facebook.com"], ["__tn__", "mibextid", "extid", "tracking"], []),
        (["wikipedia.org"], ["wprov"], []),
    ]

    public static func clean(_ url: String) -> String {
        guard var parts = URLComponents(string: url), let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let items = parts.percentEncodedQueryItems, !items.isEmpty else { return url }
        let host = (parts.host ?? "").lowercased()
        let rules = sites.filter { $0.sites.contains { host == $0 || host.hasSuffix("." + $0) } }
        let kept = items.filter { item in
            let name = (item.name.removingPercentEncoding ?? item.name).lowercased()
            if global.contains(name) || prefixes.contains(where: name.hasPrefix) { return false }
            return !rules.contains { $0.names.contains(name) || $0.prefixes.contains(where: name.hasPrefix) }
        }
        guard kept.count < items.count else { return url }
        parts.percentEncodedQueryItems = kept.isEmpty ? nil : kept
        return parts.string ?? url
    }
}

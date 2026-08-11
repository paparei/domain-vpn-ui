<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Transitional//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-transitional.dtd">
<html xmlns="http://www.w3.org/1999/xhtml">
<head>
<meta http-equiv="X-UA-Compatible" content="IE=Edge" />
<meta http-equiv="Content-Type" content="text/html; charset=utf-8" />
<meta http-equiv="Pragma" content="no-cache" />
<meta http-equiv="Expires" content="-1" />
<link rel="shortcut icon" href="images/favicon.png" />
<link rel="icon" href="images/favicon.png" />
<title>Domain VPN</title>
<link rel="stylesheet" type="text/css" href="/index_style.css" />
<link rel="stylesheet" type="text/css" href="/form_style.css" />
<style type="text/css">
#domainvpnui-controls{display:flex;gap:6px;align-items:center;margin:8px 0}#domainvpnui-domain{box-sizing:border-box;flex:1;height:28px;padding:4px 7px}#domainvpnui-list{box-sizing:border-box;width:100%;height:300px;padding:4px;background:#2f3a3e;color:#fff;border:1px solid #6b8fa3}#domainvpnui-actions{display:flex;gap:6px;justify-content:center;margin-top:8px}#domainvpnui-status{min-height:20px;margin-top:8px;padding:7px;color:#fff;background:#2f3a3e;border-left:4px solid #5eaec0}#domainvpnui-status.error{border-left-color:#d45f5f}.domainvpnui-button{min-width:85px}.domainvpnui-note{margin:10px 0;color:#ddd}
</style>
<script type="text/javascript" src="/state.js"></script>
<script type="text/javascript" src="/general.js"></script>
<script type="text/javascript" src="/popup.js"></script>
<script type="text/javascript" src="/help.js"></script>
<script type="text/javascript" src="/tmhist.js"></script>
<script type="text/javascript" src="/tmmenu.js"></script>
<script type="text/javascript">
//<![CDATA[
var domainVpnState = { token: "", domains: [] };
var domainVpnBusy = false;

function domainVpnSetBusy(value) {
    domainVpnBusy = value;
    var controls = document.querySelectorAll("#domainvpnui-domain, #domainvpnui-list, .domainvpnui-button");
    for (var i = 0; i < controls.length; i++) controls[i].disabled = value;
}

function domainVpnStatus(message, error) {
    var status = document.getElementById("domainvpnui-status");
    status.className = error ? "error" : "";
    status.textContent = message || "Ready.";
}

function domainVpnRender(domains) {
    var list = document.getElementById("domainvpnui-list");
    while (list.firstChild) list.removeChild(list.firstChild);
    for (var i = 0; i < domains.length; i++) {
        var option = document.createElement("option");
        option.value = domains[i];
        option.textContent = domains[i];
        list.appendChild(option);
    }
}

function domainVpnAcceptState(data, render) {
    if (!data || !/^[0-9a-f]{64}$/.test(data.token) || !Array.isArray(data.domains)) throw new Error("Invalid UI state.");
    domainVpnState.token = data.token;
    domainVpnState.domains = data.domains;
    if (render) domainVpnRender(data.domains);
    domainVpnStatus(data.message || "Ready.", !data.ok);
}

function domainVpnLoad(expectedRequest, attempt) {
    var xhr = new XMLHttpRequest();
    xhr.open("GET", "/ext/domain-vpn-ui/state.json?_=" + new Date().getTime(), true);
    xhr.onreadystatechange = function () {
        if (xhr.readyState !== 4) return;
        if (xhr.status === 200) {
            try {
                var data = JSON.parse(xhr.responseText);
                if (expectedRequest && String(data.request) !== expectedRequest) {
                    if (attempt < 120) {
                        window.setTimeout(function () { domainVpnLoad(expectedRequest, attempt + 1); }, 500);
                        return;
                    }
                    throw new Error("The router action timed out. Reload before retrying.");
                }
                domainVpnAcceptState(data, !expectedRequest || data.ok);
                domainVpnSetBusy(false);
                return;
            } catch (error) {
                domainVpnStatus(error.message, true);
            }
        } else {
            domainVpnStatus("Cannot load the policy state.", true);
        }
        domainVpnSetBusy(false);
    };
    xhr.send(null);
}

function domainVpnSubmit(action, domain) {
    if (domainVpnBusy || !domainVpnState.token) return;
    var request = String(new Date().getTime());
    document.getElementById("domainvpnui-custom").value = JSON.stringify({
        domainvpnui_action: action,
        domainvpnui_domain: domain || "",
        domainvpnui_request: request,
        domainvpnui_token: domainVpnState.token
    });
    domainVpnSetBusy(true);
    domainVpnStatus("Working...", false);
    document.getElementById("domainvpnui-form").submit();
    window.setTimeout(function () { domainVpnLoad(request, 0); }, 500);
}

function domainVpnAdd() {
    var input = document.getElementById("domainvpnui-domain");
    var domain = input.value.replace(/^\s+|\s+$/g, "").toLowerCase();
    if (!domain) {
        domainVpnStatus("Enter a domain.", true);
        input.focus();
        return;
    }
    input.value = "";
    domainVpnSubmit("add", domain);
}

function domainVpnRemove() {
    var list = document.getElementById("domainvpnui-list");
    if (list.selectedIndex < 0) {
        domainVpnStatus("Select a domain to remove.", true);
        return;
    }
    var domain = list.options[list.selectedIndex].value;
    if (window.confirm("Remove " + domain + "?")) domainVpnSubmit("delete", domain);
}

function domainVpnInitial() {
    document.getElementById("domainvpnui-current-page").value = window.location.pathname.substring(1);
    document.getElementById("domainvpnui-next-page").value = window.location.pathname.substring(1);
    if (typeof show_menu === "function") show_menu();
    document.getElementById("domainvpnui-domain").onkeydown = function (event) {
        event = event || window.event;
        if ((event.key && event.key === "Enter") || event.keyCode === 13) {
            if (event.preventDefault) event.preventDefault();
            domainVpnAdd();
            return false;
        }
        return true;
    };
    domainVpnSetBusy(true);
    domainVpnLoad("", 0);
}
//]]>
</script>
</head>
<body onload="domainVpnInitial();">
<div id="TopBanner"></div>
<div id="Loading" class="popup_bg"></div>
<iframe name="domainvpnui-hidden" id="domainvpnui-hidden" src="about:blank" width="0" height="0" frameborder="0" title="Router action result"></iframe>
<form method="post" name="domainvpnui-form" id="domainvpnui-form" action="/start_apply.htm" target="domainvpnui-hidden">
<input type="hidden" name="action_script" value="start_domainvpnui" />
<input type="hidden" name="current_page" id="domainvpnui-current-page" value="" />
<input type="hidden" name="next_page" id="domainvpnui-next-page" value="" />
<input type="hidden" name="modified" value="0" />
<input type="hidden" name="action_mode" value="apply" />
<input type="hidden" name="action_wait" value="1" />
<input type="hidden" name="amng_custom" id="domainvpnui-custom" value="" />
</form>
<table class="content" align="center" cellpadding="0" cellspacing="0">
<tr>
<td width="17">&nbsp;</td>
<td valign="top" width="202"><div id="mainMenu"></div><div id="subMenu"></div></td>
<td valign="top">
<div id="tabMenu" class="submenuBlock"></div>
<table width="98%" border="0" align="left" cellpadding="0" cellspacing="0">
<tr><td valign="top">
<table width="760" border="0" cellpadding="4" cellspacing="0" bordercolor="#6b8fa3" class="FormTitle" id="FormTitle">
<tbody><tr bgcolor="#4D595D"><td valign="top">
<div>&nbsp;</div>
<div class="formfonttitle" style="text-align:center;">Domain VPN</div>
<div style="margin:10px 0 10px 5px;" class="splitLine"></div>
<div class="formfontdesc">Add or remove domains in the existing blocked-domain policy, then apply the existing routing policy when needed.</div>
<table width="100%" border="1" align="center" cellpadding="4" cellspacing="0" bordercolor="#6b8fa3" class="FormTable">
<thead><tr><td>Domains routed through VPN</td></tr></thead>
<tr><td>
<label for="domainvpnui-domain">Domain</label>
<div id="domainvpnui-controls">
<input type="text" id="domainvpnui-domain" maxlength="253" autocomplete="off" autocapitalize="none" spellcheck="false" placeholder="example.com" />
<input type="button" class="button_gen domainvpnui-button" value="Add" onclick="domainVpnAdd();" />
</div>
<label for="domainvpnui-list">Current domains</label>
<select id="domainvpnui-list" size="15" aria-describedby="domainvpnui-status"></select>
<div id="domainvpnui-actions">
<input type="button" class="button_gen domainvpnui-button" value="Remove" onclick="domainVpnRemove();" />
<input type="button" class="button_gen domainvpnui-button" value="Reload" onclick="domainVpnSubmit('reload', '');" />
<input type="button" class="button_gen domainvpnui-button" value="Apply" onclick="if(window.confirm('Apply the existing routing policy now?'))domainVpnSubmit('apply', '');" />
</div>
<div id="domainvpnui-status" role="status" aria-live="polite">Loading...</div>
<div class="domainvpnui-note">Changes update only <code>policy_Blocked_domainlist</code>. Apply invokes the existing routing script; cron remains unchanged.</div>
</td></tr>
</table>
</td></tr></tbody>
</table>
</td></tr>
</table>
</td>
</tr>
</table>
<div id="footer"></div>
</body>
</html>

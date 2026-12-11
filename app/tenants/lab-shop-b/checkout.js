/* Checkout script for tenant lab-shop-b (teaching lab, fictional data only). */
(function () {
  "use strict";
  var form = document.getElementById("checkout-form");
  if (!form) {
    return;
  }
  form.addEventListener("submit", function (ev) {
    ev.preventDefault();
    var card = (document.getElementById("card_number").value || "").replace(/\D/g, "");
    // The platform never receives the card number: only a demo token with the last 4 digits is sent.
    var body = {
      item_code: form.elements.item_code.value,
      quantity: 1,
      customer_name: form.elements.customer_name.value,
      email: form.elements.email.value,
      phone: form.elements.phone.value,
      payment_token: "demo_tok_" + card.slice(-4)
    };
    fetch("/api/shops/" + form.getAttribute("data-shop") + "/orders", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(body)
    }).then(function (r) {
      return r.json();
    }).then(function (d) {
      document.getElementById("result").textContent = d.order_no ? ("order " + d.order_no) : "order failed";
    });
  });
})();

"use strict";

const naira = new Intl.NumberFormat("en-NG", {
  style: "currency",
  currency: "NGN",
  maximumFractionDigits: 2,
});

const state = {
  products: [],
  customers: [],
  cart: [],
};

const $ = (id) => document.getElementById(id);

let messageTimer = null;

function showMessage(text, isError = false) {
  const box = $("message");
  box.textContent = text;
  box.classList.toggle("error", isError);
  box.hidden = false;
  if (messageTimer) clearTimeout(messageTimer);
  messageTimer = setTimeout(() => {
    box.hidden = true;
  }, 6000);
}

async function api(path, options = {}) {
  const response = await fetch(path, {
    headers: { "Content-Type": "application/json" },
    ...options,
  });
  if (response.status === 204) return null;

  const text = await response.text();
  let data = null;
  if (text) {
    try {
      data = JSON.parse(text);
    } catch {
      data = null;
    }
  }
  if (!response.ok) {
    const detail = data && data.detail ? data.detail : `Request failed (${response.status})`;
    throw new Error(typeof detail === "string" ? detail : JSON.stringify(detail));
  }
  return data;
}

function cell(row, text, className) {
  const td = document.createElement("td");
  td.textContent = text;
  if (className) td.className = className;
  row.appendChild(td);
  return td;
}

function emptyRow(tbody, columns, text) {
  tbody.replaceChildren();
  const row = document.createElement("tr");
  row.className = "empty";
  const td = document.createElement("td");
  td.colSpan = columns;
  td.textContent = text;
  row.appendChild(td);
  tbody.appendChild(row);
}

function fillSelect(select, items, placeholder, labelFor) {
  const current = select.value;
  select.replaceChildren();
  if (placeholder) {
    const option = document.createElement("option");
    option.value = "";
    option.textContent = placeholder;
    select.appendChild(option);
  }
  for (const item of items) {
    const option = document.createElement("option");
    option.value = String(item.id);
    option.textContent = labelFor(item);
    select.appendChild(option);
  }
  if (current) select.value = current;
}

/* ------------------------------------------------------------------ products */

function renderProducts() {
  const tbody = $("product-list");
  if (state.products.length === 0) {
    emptyRow(tbody, 4, "No products yet.");
  } else {
    tbody.replaceChildren();
    for (const product of state.products) {
      const row = document.createElement("tr");
      cell(row, product.name);
      cell(row, product.sku);
      cell(row, naira.format(Number(product.unit_price)), "right");
      cell(row, String(product.stock_qty), "right");
      tbody.appendChild(row);
    }
  }

  fillSelect($("sale-product"), state.products, null, (p) => `${p.name} (${p.stock_qty} in stock)`);
  updateSelectedPrice();
}

async function loadProducts() {
  state.products = await api("/products?limit=500");
  renderProducts();
}

/* ----------------------------------------------------------------- customers */

function renderCustomers() {
  const options = state.customers.map((c) => ({ id: c.id, name: c.name }));
  fillSelect($("sale-customer"), options, "Walk-in / paid in full", (c) => c.name);
  const paymentSelect = $("payment-customer");
  const current = paymentSelect.value;
  paymentSelect.replaceChildren();
  const placeholder = document.createElement("option");
  placeholder.value = "";
  placeholder.textContent = state.customers.length ? "Select customer" : "No customers yet";
  paymentSelect.appendChild(placeholder);
  for (const customer of state.customers) {
    const option = document.createElement("option");
    option.value = String(customer.id);
    option.textContent = customer.name;
    paymentSelect.appendChild(option);
  }
  if (current) paymentSelect.value = current;
}

async function loadCustomers() {
  state.customers = await api("/customers?limit=500");
  renderCustomers();
}

async function loadDebtors() {
  const debtors = await api("/debts/outstanding");
  const tbody = $("debtor-list");
  if (debtors.length === 0) {
    emptyRow(tbody, 3, "No outstanding debt.");
    return;
  }
  tbody.replaceChildren();
  for (const debtor of debtors) {
    const row = document.createElement("tr");
    cell(row, debtor.customer_name);
    cell(row, debtor.phone || "—");
    cell(row, naira.format(Number(debtor.balance)), "right");
    tbody.appendChild(row);
  }
}

/* --------------------------------------------------------------------- cart */

function cartTotal() {
  return state.cart.reduce((sum, line) => sum + line.quantity * Number(line.unitPrice), 0);
}

function renderCart() {
  const tbody = $("cart-lines");
  if (state.cart.length === 0) {
    emptyRow(tbody, 4, "No lines yet.");
    $("cart-total").textContent = naira.format(0);
    return;
  }

  tbody.replaceChildren();
  for (const [index, line] of state.cart.entries()) {
    const row = document.createElement("tr");
    cell(row, line.name);
    cell(row, String(line.quantity), "right");
    cell(row, naira.format(line.quantity * Number(line.unitPrice)), "right");
    const actions = document.createElement("td");
    actions.className = "right";
    const remove = document.createElement("button");
    remove.type = "button";
    remove.className = "secondary";
    remove.textContent = "Remove";
    remove.addEventListener("click", () => {
      state.cart.splice(index, 1);
      renderCart();
    });
    actions.appendChild(remove);
    row.appendChild(actions);
    tbody.appendChild(row);
  }
  $("cart-total").textContent = naira.format(cartTotal());
}

function updateSelectedPrice() {
  const product = state.products.find((p) => String(p.id) === $("sale-product").value);
  $("sale-price").value = product ? naira.format(Number(product.unit_price)) : "—";
}

function addLine() {
  const productId = $("sale-product").value;
  const product = state.products.find((p) => String(p.id) === productId);
  const quantity = Number.parseInt($("sale-qty").value, 10);
  if (!product) {
    showMessage("Choose a product first.", true);
    return;
  }
  if (!Number.isInteger(quantity) || quantity < 1) {
    showMessage("Quantity must be a whole number of at least 1.", true);
    return;
  }

  const existing = state.cart.find((line) => String(line.productId) === productId);
  if (existing) {
    existing.quantity += quantity;
  } else {
    state.cart.push({
      productId: product.id,
      name: product.name,
      unitPrice: product.unit_price,
      quantity,
    });
  }
  renderCart();
}

/* --------------------------------------------------------------------- sales */

async function loadSales() {
  const sales = await api("/sales?limit=10");
  const tbody = $("sale-list");
  if (sales.length === 0) {
    emptyRow(tbody, 6, "No sales yet.");
    return;
  }
  tbody.replaceChildren();
  for (const sale of sales) {
    const row = document.createElement("tr");
    cell(row, String(sale.id));
    cell(row, new Date(sale.created_at).toLocaleString());
    cell(row, sale.customer_name || "Walk-in");
    cell(row, naira.format(Number(sale.total)), "right");
    cell(row, naira.format(Number(sale.paid_amount)), "right");
    cell(row, naira.format(Number(sale.balance_due)), "right");
    tbody.appendChild(row);
  }
}

/* ------------------------------------------------------------------- reports */

async function loadReport() {
  const day = $("report-date").value;
  const query = day ? `?date=${encodeURIComponent(day)}` : "";
  const report = await api(`/reports/daily${query}`);
  $("stat-revenue").textContent = naira.format(Number(report.revenue));
  $("stat-cash").textContent = naira.format(Number(report.cash_collected));
  $("stat-debt").textContent = naira.format(Number(report.outstanding_debt));
  $("stat-items").textContent = String(report.items_sold);
  $("report-sales").textContent = String(report.sales_count);
  $("report-revenue").textContent = naira.format(Number(report.revenue));
  $("report-cash").textContent = naira.format(Number(report.cash_collected));
  $("report-debt").textContent = naira.format(Number(report.outstanding_debt));
}

/* -------------------------------------------------------------------- actions */

async function refreshAll() {
  await Promise.all([loadProducts(), loadCustomers(), loadDebtors(), loadSales(), loadReport()]);
}

async function submitProduct(event) {
  event.preventDefault();
  const form = event.currentTarget;
  const payload = {
    name: $("product-name").value,
    sku: $("product-sku").value,
    unit_price: $("product-price").value,
    stock_qty: Number.parseInt($("product-stock").value, 10) || 0,
  };
  try {
    await api("/products", { method: "POST", body: JSON.stringify(payload) });
    form.reset();
    $("product-stock").value = "0";
    await Promise.all([loadProducts(), loadReport()]);
    showMessage(`Added ${payload.name}.`);
  } catch (error) {
    showMessage(error.message, true);
  }
}

async function submitCustomer(event) {
  event.preventDefault();
  const form = event.currentTarget;
  const payload = {
    name: $("customer-name").value,
    phone: $("customer-phone").value || null,
  };
  try {
    await api("/customers", { method: "POST", body: JSON.stringify(payload) });
    form.reset();
    await loadCustomers();
    showMessage(`Added ${payload.name}.`);
  } catch (error) {
    showMessage(error.message, true);
  }
}

async function submitSale() {
  if (state.cart.length === 0) {
    showMessage("Add at least one item to the sale.", true);
    return;
  }
  const customerValue = $("sale-customer").value;
  const payload = {
    customer_id: customerValue ? Number(customerValue) : null,
    paid_amount: $("sale-paid").value || "0",
    items: state.cart.map((line) => ({ product_id: line.productId, quantity: line.quantity })),
  };

  try {
    const sale = await api("/sales", { method: "POST", body: JSON.stringify(payload) });
    state.cart = [];
    renderCart();
    $("sale-paid").value = "0";
    await Promise.all([loadProducts(), loadDebtors(), loadSales(), loadReport()]);
    showMessage(
      `Sale #${sale.id} recorded — ${naira.format(Number(sale.total))}, debt ${naira.format(
        Number(sale.balance_due),
      )}.`,
    );
  } catch (error) {
    showMessage(error.message, true);
  }
}

async function submitPayment(event) {
  event.preventDefault();
  const form = event.currentTarget;
  const customerId = $("payment-customer").value;
  if (!customerId) {
    showMessage("Choose a customer.", true);
    return;
  }
  try {
    await api("/debts/payments", {
      method: "POST",
      body: JSON.stringify({ customer_id: Number(customerId), amount: $("payment-amount").value }),
    });
    form.reset();
    await Promise.all([loadDebtors(), loadReport()]);
    showMessage("Payment recorded.");
  } catch (error) {
    showMessage(error.message, true);
  }
}

/* ----------------------------------------------------------------------- init */

document.addEventListener("DOMContentLoaded", () => {
  $("product-form").addEventListener("submit", submitProduct);
  $("customer-form").addEventListener("submit", submitCustomer);
  $("payment-form").addEventListener("submit", submitPayment);
  $("add-line").addEventListener("click", addLine);
  $("sale-submit").addEventListener("click", submitSale);
  $("sale-product").addEventListener("change", updateSelectedPrice);
  $("refresh-all").addEventListener("click", () => {
    refreshAll().catch((error) => showMessage(error.message, true));
  });
  $("report-load").addEventListener("click", () => {
    loadReport().catch((error) => showMessage(error.message, true));
  });

  const today = new Date().toISOString().slice(0, 10);
  $("report-date").value = today;

  renderCart();
  refreshAll().catch((error) => showMessage(error.message, true));
});

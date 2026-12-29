// The passkeys of the sign-in (#57). The server makes each challenge and checks each answer. This file only
// gives the challenge to the device, and sends back what the device signed.

const decode = text => {
  const base = text.replace(/-/g, "+").replace(/_/g, "/")
  const bytes = atob(base + "=".repeat((4 - (base.length % 4)) % 4))
  return Uint8Array.from(bytes, c => c.charCodeAt(0))
}

const encode = buffer => {
  let text = ""
  for (const byte of new Uint8Array(buffer)) text += String.fromCharCode(byte)
  return btoa(text).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "")
}

const known = list => (list || []).map(item => ({...item, id: decode(item.id)}))

// Asks the device for a new passkey.
const create = async options => {
  const credential = await navigator.credentials.create({
    publicKey: {
      ...options,
      challenge: decode(options.challenge),
      user: {...options.user, id: decode(options.user.id)},
      excludeCredentials: known(options.excludeCredentials),
    },
  })
  return {
    id: encode(credential.rawId),
    attestationObject: encode(credential.response.attestationObject),
    clientDataJSON: encode(credential.response.clientDataJSON),
  }
}

// Asks the device to sign with a passkey that it has.
const use = async options => {
  const credential = await navigator.credentials.get({
    publicKey: {
      ...options,
      challenge: decode(options.challenge),
      allowCredentials: known(options.allowCredentials),
    },
  })
  return {
    id: encode(credential.rawId),
    authenticatorData: encode(credential.response.authenticatorData),
    signature: encode(credential.response.signature),
    clientDataJSON: encode(credential.response.clientDataJSON),
  }
}

const words = error =>
  error && error.name === "NotAllowedError"
    ? "The device did not give a passkey"
    : "The passkey did not work in this browser"

// On the pages of an account. The page sends `passkey-create` or `passkey-use` with the options, and gets
// the answer of the device with the event that it named.
export const Passkey = {
  mounted() {
    this.handleEvent("passkey-create", ({options, reply}) => this.ask(create, options, reply))
    this.handleEvent("passkey-use", ({options, reply}) => this.ask(use, options, reply))
  },
  async ask(work, options, reply) {
    if (!window.PublicKeyCredential) {
      this.pushEvent("passkey-failed", {text: "This browser has no passkeys"})
      return
    }
    try {
      this.pushEvent(reply, {answer: await work(options)})
    } catch (error) {
      this.pushEvent("passkey-failed", {text: words(error)})
    }
  },
}

const post = (path, body) =>
  fetch(path, {
    method: "POST",
    credentials: "same-origin",
    headers: {
      "content-type": "application/json",
      "x-csrf-token": document.querySelector("meta[name='csrf-token']").getAttribute("content"),
    },
    body: JSON.stringify(body),
  })

// On the page of the sign-in, which is not a live page.
export const watchPasskeySignIn = () => {
  document.addEventListener("click", async event => {
    const button = event.target.closest("[data-passkey-sign-in]")
    if (!button) return
    const place = document.getElementById("passkey-sign-in-error")
    const show = text => {
      place.textContent = text
      place.classList.remove("hidden")
    }
    if (!window.PublicKeyCredential) return show("This browser has no passkeys")
    button.disabled = true
    try {
      const options = await (await post("/sign-in/passkey/start", {})).json()
      const answer = await use(options)
      const result = await post("/sign-in/passkey", {answer, to: button.dataset.to})
      const body = await result.json()
      if (result.ok) window.location.assign(body.to)
      else show(body.error)
    } catch (error) {
      show(words(error))
    } finally {
      button.disabled = false
    }
  })
}

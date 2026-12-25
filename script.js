const menuToggle = document.querySelector(".menu-toggle");
const navigation = document.querySelector(".main-nav");

menuToggle?.addEventListener("click", () => {
  const isOpen = navigation.classList.toggle("open");
  menuToggle.setAttribute("aria-expanded", String(isOpen));
});

navigation?.querySelectorAll("a").forEach((link) => {
  link.addEventListener("click", () => {
    navigation.classList.remove("open");
    menuToggle?.setAttribute("aria-expanded", "false");
  });
});

document.querySelector(".contact-form")?.addEventListener("submit", (event) => {
  event.preventDefault();
  const form = event.currentTarget;
  const button = form.querySelector("button");
  const formData = new FormData(form);
  const subject = encodeURIComponent("Rückfrage zur SommerTour2027");
  const body = encodeURIComponent(
    `Name: ${formData.get("name")}\nE-Mail: ${formData.get("email")}\n\nNachricht:\n${formData.get("message")}`
  );

  button.textContent = "E-Mail-Programm wird geöffnet";
  window.location.href = `mailto:nico-ostwald@outlook.de?subject=${subject}&body=${body}`;
});

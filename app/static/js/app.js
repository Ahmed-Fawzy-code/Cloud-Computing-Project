// Small progressive enhancements for PlantRelay.
// The app works without JavaScript; this file only adds convenience.

document.addEventListener("DOMContentLoaded", () => {
  // Ask for confirmation before submitting destructive forms.
  document.querySelectorAll("form[data-confirm]").forEach((form) => {
    form.addEventListener("submit", (event) => {
      if (!window.confirm(form.dataset.confirm)) {
        event.preventDefault();
      }
    });
  });

  // Show a preview of the chosen photo before uploading.
  document.querySelectorAll("input[type=file][data-preview]").forEach((input) => {
    const preview = document.getElementById(input.dataset.preview);
    if (!preview) {
      return;
    }
    input.addEventListener("change", () => {
      const file = input.files && input.files[0];
      if (!file) {
        return;
      }
      const reader = new FileReader();
      reader.onload = () => {
        preview.src = reader.result;
        preview.hidden = false;
      };
      reader.readAsDataURL(file);
    });
  });
});

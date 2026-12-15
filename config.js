// Configuração do app. A chave abaixo é a "publishable" do Supabase: ela é pública por natureza
// e só dá acesso às funções do app (as tabelas ficam fechadas).
window.APP_CONFIG = {
  name: "Quitô",
  supabaseUrl: "https://czfshejljktbhfxifnfy.supabase.co",
  supabaseKey: "sb_publishable_xVFti1i-ZUhMPszrFP3xnA_R3YUw_f9",
  // Trava anti-robô no cadastro, login e "esqueci minha senha" (Cloudflare Turnstile).
  // Cole aqui a Site Key do Turnstile. Vazio = sem verificação.
  turnstileSiteKey: "0x4AAAAAAGxTWrgN9a_uWUAJ"
};

import { lazy, Suspense, useEffect } from "react";
import { BrowserRouter, Routes, Route, Navigate } from "react-router-dom";
import { Layout } from "./components/layout/Layout";
import { settingsApi } from "./lib/api";
import { WebAdminGate } from "./components/WebAdminGate";

const DashboardPage = lazy(() => import("./pages/DashboardPage").then(module => ({ default: module.DashboardPage })));
const ChannelsPage = lazy(() => import("./pages/ChannelsPage").then(module => ({ default: module.ChannelsPage })));
const AuthChannelsPage = lazy(() => import("./pages/AuthChannelsPage").then(module => ({ default: module.AuthChannelsPage })));
const ApiKeysPage = lazy(() => import("./pages/ApiKeysPage").then(module => ({ default: module.ApiKeysPage })));
const LogsPage = lazy(() => import("./pages/LogsPage").then(module => ({ default: module.LogsPage })));
const SettingsPage = lazy(() => import("./pages/SettingsPage").then(module => ({ default: module.SettingsPage })));
const UsagePage = lazy(() => import("./pages/UsagePage").then(module => ({ default: module.UsagePage })));
const KnowledgeBasePage = lazy(() => import("./pages/KnowledgeBasePage").then(module => ({ default: module.KnowledgeBasePage })));

function App() {
  useEffect(() => {
    settingsApi.get().then((settings) => {
      document.documentElement.setAttribute("data-theme", settings.ui_theme || "dark");
      document.documentElement.lang = settings.ui_language || "zh-CN";
    }).catch(() => {});
  }, []);

  return (
    <WebAdminGate>
      <BrowserRouter>
        <Layout>
          <Suspense fallback={<div className="page-shell text-sm text-muted-foreground">加载中...</div>}>
          <Routes>
            <Route path="/" element={<DashboardPage />} />
            <Route path="/usage" element={<UsagePage />} />
            <Route path="/channels" element={<ChannelsPage />} />
            <Route path="/channels/auth" element={<AuthChannelsPage />} />
            <Route path="/api-keys" element={<ApiKeysPage />} />
            <Route path="/logs" element={<LogsPage />} />
            <Route path="/settings" element={<SettingsPage />} />
            <Route path="/services" element={<KnowledgeBasePage />} />
            <Route path="/services/knowledge-base" element={<KnowledgeBasePage />} />
            <Route path="/services/mcp" element={<KnowledgeBasePage />} />
            <Route path="/services/wiki" element={<KnowledgeBasePage />} />} />
            <Route path="*" element={<Navigate to="/" replace />} />
          </Routes>
          </Suspense>
        </Layout>
      </BrowserRouter>
    </WebAdminGate>
  );
}

export default App;
